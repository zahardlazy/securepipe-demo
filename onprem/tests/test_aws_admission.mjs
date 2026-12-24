// The AWS admission check (onprem/aws/admission/verify.mjs) against a small fake
// registry; with two image names it also checks real images in the lab Harbor:
//   NODE_EXTRA_CA_CERTS=~/lab-certs/lab-rootCA.pem node onprem/tests/test_aws_admission.mjs [signed@digest] [unsigned@digest]
import assert from "node:assert/strict";
import { createHash, createSign, generateKeyPairSync } from "node:crypto";
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { checkImage } from "../aws/admission/verify.mjs";

const BUNDLE = "application/vnd.dev.sigstore.bundle.v0.3+json";
const sha = (data) => `sha256:${createHash("sha256").update(data).digest("hex")}`;
const pair = () => generateKeyPairSync("ec", { namedCurve: "P-256" });
const pem = (key) => key.export({ type: "spki", format: "pem" });
const ours = pair(), theirs = pair();
const digest = sha("image");
const SIGN = "https://sigstore.dev/cosign/sign/v1", SBOM = "https://cyclonedx.org/bom", PROV = "https://slsa.dev/provenance/v1", SCAN = "https://securepipe.lab/attestations/vuln-summary/v1";

function bundle(predicateType, { predicate = {}, subject = digest, key = ours.privateKey, edit = (x) => x } = {}) {
  const type = "application/vnd.in-toto+json";
  const body = Buffer.from(JSON.stringify({ predicateType, predicate, subject: [{ digest: { sha256: subject.slice(7) } }] }));
  const sig = createSign("sha256").update(Buffer.concat([Buffer.from(`DSSEv1 ${type.length} ${type} ${body.length} `), body])).sign(key, "base64");
  return { dsseEnvelope: { payloadType: type, payload: Buffer.from(edit(body.toString())).toString("base64"), signatures: [{ sig }] } };
}
const good = () => [bundle(SIGN), bundle(SBOM), bundle(PROV), bundle(SCAN, { predicate: { critical: 0 } })];

const realFetch = globalThis.fetch;
function serve(bundles) {
  const files = {}, put = (kind, value) => { const data = JSON.stringify(value); files[`${kind}/${sha(data)}`] = data; return sha(data); };
  const manifests = bundles.map((b) => ({ mediaType: "application/vnd.oci.image.manifest.v1+json", digest: put("manifests", { layers: [{ mediaType: BUNDLE, digest: put("blobs", b) }] }) }));
  files[`referrers/${digest}`] = JSON.stringify({ manifests });
  globalThis.fetch = async (url) => { const body = files[url.split("/v2/app/")[1]]; return new Response(body ?? "", { status: body ? 200 : 404 }); };
}

const image = `registry.test/app@${digest}`, key = pem(ours.publicKey);
const cases = [
  ["all four proofs", good(), null],
  ["no proof at all", [], /^no valid signature, SBOM, provenance, scan summary$/],
  ["signed by another key", good().map((_, i) => bundle([SIGN, SBOM, PROV, SCAN][i], { key: theirs.privateKey, predicate: { critical: 0 } })), /^no valid signature, SBOM/],
  ["no scan summary", good().slice(0, 3), /^no valid scan summary$/],
  ["scan summary with 2 critical flaws", [...good().slice(0, 3), bundle(SCAN, { predicate: { critical: 2 } })], /^2 critical/],
  ["scan summary changed after signing", [...good().slice(0, 3), bundle(SCAN, { predicate: { critical: 2 }, edit: (x) => x.replace('"critical":2', '"critical":0') })], /^no valid scan summary$/],
  ["proofs of another image", good().map((_, i) => bundle([SIGN, SBOM, PROV, SCAN][i], { subject: sha("other"), predicate: { critical: 0 } })), /^no valid signature, SBOM/],
];
let failed = 0;
async function check(name, run, expected) {
  try {
    const reason = await run();
    if (expected) assert.match(reason ?? "allowed", expected); else assert.equal(reason, null);
    console.log(`PASS ${name}${reason ? `: ${reason}` : ": allowed"}`);
  } catch (error) { failed = 1; console.log(`FAIL ${name}: ${error.message.split("\n")[0]}`); }
}
for (const [name, bundles, expected] of cases) { serve(bundles); await check(name, () => checkImage(image, "", key), expected); }
await check("image named by tag", () => checkImage("registry.test/app:latest", "", key), /not pinned by digest/);

globalThis.fetch = realFetch;
const [signed, unsigned] = process.argv.slice(2);
if (signed) {
  const auth = `Basic ${Buffer.from(`robot$securepipe+ci:${readFileSync(`${homedir()}/secrets/harbor-robot-securepipe-ci.secret`, "utf8").trim()}`).toString("base64")}`;
  const labKey = readFileSync(new URL("../k8s/cosign.pub", import.meta.url), "utf8");
  await check("real signed image in Harbor", () => checkImage(signed, auth, labKey), null);
  await check("real signed image, wrong key", () => checkImage(signed, auth, key), /^no valid signature/);
  if (unsigned) await check("real unsigned image in Harbor", () => checkImage(unsigned, auth, labKey), /^no valid signature/);
}
process.exit(failed);
