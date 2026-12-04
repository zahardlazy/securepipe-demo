# demo-live — LIVE product demo (~2 phút) @ http://127.0.0.1:18090

## Mục tiêu
Web UI local duy nhất, dark/high-contrast, người xem thấy LIVE ACTION → LIVE SECURITY
RESPONSE → CLEAR DECISION. Không multi-tab, không raw log, không playback.

## Kiến trúc
- backend.py (Python stdlib only, WSL Ubuntu-24.04): HTTP server 127.0.0.1:18090
  + SSE /api/events + /api/state + POST /api/action, /api/reset.
- Mỗi interaction = các command THẬT trong worktree clone fresh từ gitlab/main
  (~/.demo-live-worktree): gitleaks / semgrep / trivy / quality_gate.py đúng
  config CI (onprem/ci/.gitlab-ci.yml) + cosign (key Vault transit) + kubectl
  (Kyverno admission, Harbor digest động từ deployment) + app probe qua
  kubectl get --raw service proxy.
- frontend/: index.html + style.css + app.js (EventSource; mọi state change
  đến từ SSE event của backend; không timer fake).
- Không fake, không bypass: scanner exit code + structured JSON quyết định
  BLOCKED/PASSED/VERIFIED/DENIED; lỗi hệ thống ≠ security block (ERROR).

## Files
backend.py, frontend/{index.html,style.css,app.js},
prepare.sh, start.sh, stop.sh, reset.sh, verify.sh, run/ (pid, log, reports).

## Timing đo được (11/11 lần chạy)
- Inject secret -> BLOCKED: ~0.5s (gitleaks git, 8.30.1)
- Remove secret -> PASSED: ~0.5s (drop leaking commit khỏi history)
- Add vulnerable dep -> BLOCKED: ~4.7s (semgrep 4.4s + trivy 0.1s + gate)
  django==3.0.8 -> CVE-2021-35042 CRITICAL (trivy DB thật)
- Fix vulnerability -> PASSED: ~4.2s
- Verify package -> VERIFIED: ~1.1-1.6s (cosign sig + SBOM + provenance)
- Check production -> RUNNING: ~1.0s
- Try unsigned -> DENIED: ~0.5-1.0s (Kyverno Enforce thật)
TỔNG: ~12.6-13.6s pure actions; ~90-120s kèm narration 2 phút.

## Trạng thái
- [x] Full flow 7/7 PASS x2 lần (đo timing từng action)
- [x] Reset UI + reset.sh hoạt động (worktree mới từ gitlab/main)
- [x] verify.sh 9/9 OK; secret-leakage audit sạch (PAT/token/password không
      xuất hiện trong API/SSE/log/frontend)
- [x] check-demo.sh legacy: OK 112 / CHU Y 0 / LOI 0 (flow cũ không bị phá)

## Lưu ý vận hành
- WSL có thể tự tắt khi idle -> backend chạy nohup trong WSL giữ WSL sống
  suốt phiên demo. Nếu VM vẫn restart: ./stop.sh && ./start.sh (sau đó chạy
  onprem/up.sh nếu docker containers chưa đủ).
- Harbor/Vault/Kyverno cần up trước: dùng prepare.sh (warm trivy DB + semgrep
  rules, KHÔNG chạy demo để lưu playback).
- Kyverno PolicyReport stale khi Harbor vừa restart: delete reports +
  rollout restart kyverno-reports-controller -> rescan pass lại.
