// Checks that an image carries the four proofs of the SecurePipe pipeline, the
// same ones the Kyverno policy verify-securepipe-images requires.  No
// dependencies: Node's own crypto and fetch.
import { createHash, createVerify } from "node:crypto";

const BUNDLE = "application/vnd.dev.sigstore.bundle.v0.3+json";
const PROOFS = {
  "signature": "https://sigstore.dev/cosign/sign/v1",
  "SBOM": "https://cyclonedx.org/bom",
  "provenance": "https://slsa.dev/provenance/v1",
  "scan summary": "https://securepipe.lab/attestations/vuln-summary/v1",
};

// The signature covers the DSSE pre-authentication encoding, not the bare payload.
function signedStatement({ payloadType, payload, signatures }, publicKey) {
  const body = Buffer.from(payload, "base64");
  const signed = Buffer.concat([Buffer.from(`DSSEv1 ${payloadType.length} ${payloadType} ${body.length} `), body]);
  const ok = signatures.some(({ sig }) =>
    createVerify("sha256").update(signed).verify(publicKey, Buffer.from(sig, "base64")));
  return ok ? JSON.parse(body) : null;
}

export async function checkImage(image, authorization, publicKey) {
  const match = /^([^/]+)\/(.+)@(sha256:[0-9a-f]{64})$/.exec(image);
  if (!match) return `${image} is not pinned by digest`;
  const [, host, repo, digest] = match;
  const read = async (path, accept = "*/*") => {
    const res = await fetch(`https://${host}/v2/${repo}/${path}`, { headers: { authorization, accept } });
    if (!res.ok) throw new Error(`registry answered ${res.status} for ${path.split("/")[0]}`);
    const data = Buffer.from(await res.arrayBuffer());
    const wanted = /^(?:blobs|manifests)\/sha256:([0-9a-f]{64})$/.exec(path);
    if (wanted && createHash("sha256").update(data).digest("hex") !== wanted[1]) throw new Error("registry content does not match its digest");
    return JSON.parse(data);
  };

  const index = await read(`referrers/${digest}`, "application/vnd.oci.image.index.v1+json");
  const valid = {};
  for (const entry of index.manifests ?? []) {
    const manifest = await read(`manifests/${entry.digest}`, entry.mediaType);
    for (const layer of manifest.layers.filter((l) => l.mediaType === BUNDLE)) {
      const { dsseEnvelope } = await read(`blobs/${layer.digest}`);
      const statement = dsseEnvelope && signedStatement(dsseEnvelope, publicKey);
      if (statement?.subject?.some((s) => `sha256:${s.digest?.sha256}` === digest)) valid[statement.predicateType] = statement.predicate;
    }
  }
  const missing = Object.keys(PROOFS).filter((name) => !(PROOFS[name] in valid));
  if (missing.length) return `no valid ${missing.join(", ")}`;
  const { critical } = valid[PROOFS["scan summary"]];
  return critical === 0 ? null : `${critical} critical vulnerabilities`;
}
