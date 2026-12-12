"""Settings from onprem/dashboard/.env (plain KEY=VALUE, no interpolation: Harbor robot names contain '$')."""
import os
from dataclasses import dataclass
from pathlib import Path

DASH = Path(__file__).resolve().parent.parent


def _load_env(path: Path) -> dict:
    env = {}
    for line in path.read_text().splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            key, value = line.split("=", 1)
            env[key.strip()] = value.strip()
    return env


@dataclass(frozen=True, repr=False)
class Settings:
    bind: str
    port: int
    ca_file: str
    gitlab_url: str
    gitlab_project_id: str
    gitlab_token: str
    harbor_url: str
    harbor_project: str
    harbor_repo: str
    harbor_user: str
    harbor_secret: str
    vault_url: str
    vault_token: str
    vault_transit_key: str
    dojo_url: str
    dojo_token: str
    dojo_engagement_id: str
    k8s_api: str
    k8s_token: str
    k8s_ca_file: str
    docker_sock: str

    def __repr__(self) -> str:
        return "Settings(<redacted>)"


ENV = Path(os.environ.get("SECUREPIPE_CONSOLE_ENV", Path.home() / ".securepipe-console/env"))


def load_settings(path: Path = ENV) -> Settings:
    e = _load_env(path)
    return Settings(
        bind=e.get("BIND", "127.0.0.1"),
        port=int(e.get("PORT", "18090")),
        ca_file=e["CA_FILE"],
        gitlab_url=e["GITLAB_URL"].rstrip("/"),
        gitlab_project_id=e["GITLAB_PROJECT_ID"],
        gitlab_token=e["GITLAB_TOKEN"],
        harbor_url=e["HARBOR_URL"].rstrip("/"),
        harbor_project=e["HARBOR_PROJECT"],
        harbor_repo=e["HARBOR_REPO"],
        harbor_user=e["HARBOR_USER"],
        harbor_secret=e["HARBOR_SECRET"],
        vault_url=e["VAULT_URL"].rstrip("/"),
        vault_token=e["VAULT_TOKEN"],
        vault_transit_key=e.get("VAULT_TRANSIT_KEY", "cosign"),
        dojo_url=e["DOJO_URL"].rstrip("/"),
        dojo_token=e.get("DOJO_TOKEN", ""),
        dojo_engagement_id=e.get("DOJO_ENGAGEMENT_ID", "1"),
        k8s_api=e["K8S_API"].rstrip("/"),
        k8s_token=e["K8S_TOKEN"],
        k8s_ca_file=e["K8S_CA_FILE"],
        docker_sock=e.get("DOCKER_SOCK", "/var/run/docker.sock"),
    )
