// Stage-grouped layout. Groups follow onprem/ci/.gitlab-ci.yml stage order; services sit on a rail under the
// stage that uses them so their (on-demand) edges stay short and vertical.
export const CARD_W = 176;
export const CARD_H = 58;
export const GROUP_W = 200;
export const GROUP_GAP = 46;
export const GROUP_HEAD = 40;
export const CARD_GAP = 10;
export const GROUP_H = GROUP_HEAD + 3 * (CARD_H + CARD_GAP) + 6;
export const RAIL_W = 200;
export const RAIL_H = 66;
export const RAIL_Y = [GROUP_H + 58, GROUP_H + 58 + RAIL_H + 22];

export const GROUPS = [
  { id: "g-source", label: "Source", members: ["developer", "gitlab"] },
  { id: "g-scan", label: "Scan", members: ["gitleaks", "semgrep", "trivy-fs"] },
  { id: "g-gate", label: "Gate & report", members: ["quality-gate", "defectdojo-upload"] },
  { id: "g-build", label: "Build & scan image", members: ["kaniko-build", "sbom-syft", "trivy-image"] },
  { id: "g-supply", label: "Sign · attest · verify", members: ["cosign-sign", "cosign-attest", "cosign-verify"] },
  { id: "g-deploy", label: "Deploy", members: ["deploy-securepipe", "vault-jwt-proof"] },
  { id: "g-runtime", label: "Runtime", members: ["kyverno", "app"] },
];

export const RAIL = {
  defectdojo: { group: "g-gate", row: 0 },
  harbor: { group: "g-build", row: 0 },
  vault: { group: "g-supply", row: 0 },
  k3s: { group: "g-deploy", row: 0 },
  sonarqube: { group: "g-scan", row: 1 },
  "harbor-scanner": { group: "g-build", row: 1 },
};

export const groupX = (i) => i * (GROUP_W + GROUP_GAP);
export const GROUP_OF = Object.fromEntries(GROUPS.flatMap((g) => g.members.map((m) => [m, g.id])));
export const CANVAS_W = groupX(GROUPS.length - 1) + GROUP_W;
export const CANVAS_H = RAIL_Y[1] + RAIL_H;

// absolute top-left of every member/rail node (canvas units)
export function absolutePositions() {
  const pos = {};
  GROUPS.forEach((g, gi) => {
    g.members.forEach((m, mi) => {
      pos[m] = { x: groupX(gi) + (GROUP_W - CARD_W) / 2, y: GROUP_HEAD + mi * (CARD_H + CARD_GAP), w: CARD_W, h: CARD_H };
    });
  });
  for (const [id, r] of Object.entries(RAIL)) {
    const gi = GROUPS.findIndex((g) => g.id === r.group);
    pos[id] = { x: groupX(gi), y: RAIL_Y[r.row], w: RAIL_W, h: RAIL_H };
  }
  return pos;
}
