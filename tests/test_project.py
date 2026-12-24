"""Static guardrails. Do not confuse them with runtime escape/egress testing."""
from pathlib import Path
import json
import subprocess
import tomllib
import unittest
import yaml

ROOT = Path(__file__).resolve().parents[1]


class ProjectContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.c = yaml.safe_load((ROOT / "compose.yaml").read_text())
        cls.s = cls.c["services"]["workspace"]

    def test_hardening(self):
        self.assertFalse(self.s["privileged"])
        self.assertNotEqual(self.s.get("network_mode"), "host")
        self.assertIn("ALL", self.s["cap_drop"])
        self.assertIn("AUDIT_WRITE", self.s["cap_add"])
        self.assertIn("no-new-privileges:true", self.s["security_opt"])
        self.assertLessEqual(self.s["pids_limit"], 256)
        self.assertNotIn("/var/run/docker.sock", str(self.s))

    def test_exact_mount_allowlist(self):
        self.assertEqual(
            set(self.s["volumes"]),
            {
                "./persistent/ssh/ssh_host_ed25519_key:/etc/ssh/ssh_host_ed25519_key:ro",
                "./persistent/ssh/ssh_host_ed25519_key.pub:/etc/ssh/ssh_host_ed25519_key.pub:ro",
                "./persistent/ssh/authorized_keys:/home/agent/.ssh/authorized_keys:rw",
                "./persistent/ssh/known_hosts:/home/agent/.ssh/known_hosts:rw",
                "./persistent/codex:/home/agent/.codex-auth:rw",
                "./persistent/claude/.credentials.json:/home/agent/.claude/.credentials.json:rw",
                "./persistent/gh/token:/opt/agent-secrets/gh_token:ro",
                "./persistent/git:/home/agent/.config/git:rw",
            },
        )
        self.assertEqual(len(self.s["volumes"]), 8)

    def test_network(self):
        self.assertTrue(self.c["networks"]["sandbox"]["external"])
        self.assertTrue(self.s["ports"][0].startswith("${TAILSCALE_IP:"))
        self.assertNotIn("GH_TOKEN", self.s["environment"])
        self.assertFalse(any("100.118.53.107" in str(x) for x in self.s["environment"].values()))
        self.assertEqual(self.s["environment"]["DOCKER_HOST"], "tcp://dind:2375")
        self.assertIn("dind", self.s["depends_on"])

    def test_dind_service_and_isolation(self):
        self.assertIn("dind", self.c["services"])
        dind = self.c["services"]["dind"]
        self.assertTrue(dind["privileged"])
        self.assertEqual(dind.get("networks"), ["sandbox"])
        self.assertNotIn("/var/run/docker.sock", str(dind))
        self.assertNotIn("ports", dind)
        self.assertEqual(dind.get("restart"), "no")
        self.assertIn("docker:dind", dind.get("image", ""))

    def test_image_contains_expected_tools(self):
        d = (ROOT / "Dockerfile").read_text()
        for v in (
            "debian:trixie-slim", "git gnupg", "cli/cli/releases/latest", "sha256sum -c gh.sha256", "--attach", "starship", "fastfetch", "eza",
            "docker:cli", "node:current-trixie-slim", "docker compose version", "docker buildx version", "socat", "DOCKER_HOST=tcp://dind:2375",
            "scripts/codex-wrapper.sh",
            "zsh-autosuggestions", "zsh-syntax-highlighting", "openssh-server",
            "npm install --global", "--allow-scripts=@opencode/cli,@anthropic-ai/claude-code", "--prefix /home/agent/.npm-global", "/home/agent/.npmrc",
            "@openai/codex", "@anthropic-ai/claude-code", "@opencode/cli@${OPENCODE_VERSION}", "config/opencode", "antigravity.google/cli/install.sh",
            "scripts/agent-update.sh", "/home/agent/.local/bin/codex",
            "config/tmux.conf",
            "config/nvim",
            "config/claude",
            "config/gemini",
            "gh-wrapper.sh", "credential.https://github.com.helper", "useradd --create-home",
            ".config/git",
        ):
            with self.subTest(v=v):
                self.assertIn(v, d)
        sshd = (ROOT / "sshd_config").read_text()
        for v in ("PasswordAuthentication no", "AllowUsers agent", "PermitRootLogin no", "AllowAgentForwarding no"):
            self.assertIn(v, sshd)

    def test_shell_defaults(self):
        z = (ROOT / "config/agent.zshrc").read_text()
        for v in ("oh-my-zsh.sh", "starship init zsh", "fastfetch", "eza --icons", "zsh-autosuggestions", "DOCKER_HOST"):
            self.assertIn(v, z)
        tomllib.loads((ROOT / "config/starship.toml").read_text())
        tomllib.loads((ROOT / "config/codex.toml").read_text())
        tmux = (ROOT / "config/tmux.conf").read_text()
        self.assertIn("mouse on", tmux)
        self.assertIn("history-limit 100000", tmux)
        self.assertIn("focus-events on", tmux)
        self.assertIn("allow-passthrough on", tmux)
        notify = (ROOT / "scripts/agent-notify.sh").read_text()
        self.assertIn("]99;i=1", notify)
        self.assertIn("Ptmux;", notify)
        claude_settings = (ROOT / "config/claude/settings.json").read_text()
        self.assertIn("agent-notify claude", claude_settings)
        self.assertIn("CLAUDE_CODE_STOP_HOOK_BLOCK_CAP", claude_settings)
        self.assertIn("notifications_disabled", claude_settings)
        self.assertIn('"model": "sonnet"', claude_settings)
        self.assertIn("agent-notify", (ROOT / "config/codex.toml").read_text())
        self.assertIn("agent-notify agy", (ROOT / "config/gemini/config/hooks.json").read_text())
        self.assertTrue((ROOT / "config/nvim/init.lua").is_file())
        self.assertTrue((ROOT / "config/nvim/lua/plugins.lua").is_file())
        self.assertTrue((ROOT / "config/nvim/lua/mappings.lua").is_file())
        self.assertTrue((ROOT / "config/nvim/lua/options.lua").is_file())
        self.assertTrue((ROOT / "config/claude/settings.json").is_file())
        self.assertTrue((ROOT / "config/claude/statusline.sh").is_file())
        self.assertTrue((ROOT / "config/claude/CLAUDE.md").is_file())
        self.assertTrue((ROOT / "config/gemini/settings.json").is_file())
        self.assertTrue((ROOT / "config/gemini/themes/catppuccin-mocha.json").is_file())

    def test_setup_persists_only_explicit_files(self):
        setup = (ROOT / "scripts/setup.sh").read_text()
        for v in (
            "ssh-keygen -y", "ssh/host_keys/", "/etc/ssh/ssh_host_ed25519_key",
            "persistent/ssh/authorized_keys", "persistent/ssh/known_hosts",
            'AUTH_FILE="$CODEX_DIR/auth.json"', 'AUTH_LOCK="$CODEX_DIR/auth.lock"', "chmod 0700",
            "persistent/claude/.credentials.json",
            "persistent/gh/token", "persistent/git",
            "chown 10001:10001", "chmod 0400",
        ):
            self.assertIn(v, setup)
        gh = (ROOT / "scripts/gh-wrapper.sh").read_text()
        self.assertIn("export GH_TOKEN", gh)
        self.assertIn("exec /usr/bin/gh", gh)
        self.assertIn("/opt/agent-secrets/gh_token", gh)
        self.assertIn("read -rs TOKEN", (ROOT / "scripts/set-gh-token.sh").read_text())
        self.assertIn("set-gh-token.sh", (ROOT / "README.md").read_text())
        self.assertIn("import-git-config.sh", (ROOT / "README.md").read_text())
        self.assertIn("reset-git-config.sh", (ROOT / "README.md").read_text())

    def test_git_config_import_and_reset_scripts(self):
        import_sh = (ROOT / "scripts/import-git-config.sh").read_text()
        self.assertIn("persistent/git/config", import_sh)
        self.assertIn("user.name", import_sh)
        self.assertIn("user.email", import_sh)
        reset_sh = (ROOT / "scripts/reset-git-config.sh").read_text()
        self.assertIn("persistent/git/config", reset_sh)

    def test_destroy_removes_all_generated_state(self):
        d = (ROOT / "scripts/destroy.sh").read_text()
        for v in (
            "docker compose down --remove-orphans --volumes",
            "firewall.sh remove", "persistent/ssh/ssh_host_ed25519_key",
            "persistent/ssh/authorized_keys", "persistent/ssh/known_hosts",
            "persistent/codex/auth.json", "persistent/codex/auth.lock", "persistent/claude/.credentials.json",
            "persistent/gh/token", "persistent/git/config",
            "ssh/authorized_keys .env",
        ):
            self.assertIn(v, d)

    def test_all_shell_scripts_have_valid_bash_syntax(self):
        for file in (ROOT / "scripts").glob("*.sh"):
            with self.subTest(file=file.name):
                subprocess.run(["bash", "-n", str(file)], check=True)

    def test_everything_is_english(self):
        for file in (ROOT / "scripts").glob("*.sh"):
            self.assertNotIn("Destruir", file.read_text())


    def test_dockerignore_allows_all_copied_scripts(self):
        di = (ROOT / '.dockerignore').read_text()
        self.assertIn('!scripts/container-entrypoint.sh', di)
        self.assertIn('!scripts/codex-wrapper.sh', di)
        self.assertIn('!scripts/gh-wrapper.sh', di)
        self.assertIn('!scripts/agent-notify.sh', di)
        self.assertIn('!scripts/agent-update.sh', di)

    def test_entrypoint_docker_sock_proxy(self):
        entrypoint = (ROOT / "scripts/container-entrypoint.sh").read_text()
        self.assertIn("socat UNIX-LISTEN:/var/run/docker.sock", entrypoint)
        self.assertIn("TCP:dind:2375", entrypoint)
        self.assertIn("ensure_codex_link", entrypoint)
        self.assertIn("CODEX_AUTH_DIR=/home/agent/.codex-auth", entrypoint)
        self.assertIn('CODEX_AUTH_FILE="$CODEX_AUTH_DIR/auth.json"', entrypoint)
        self.assertIn('CODEX_AUTH_LOCK="$CODEX_AUTH_DIR/auth.lock"', entrypoint)
        self.assertIn("auth-operation", entrypoint)
        self.assertIn("== {}", entrypoint)

    def test_codex_auth_isolated_directory_not_full_codex_home(self):
        self.assertEqual(self.s["environment"]["CODEX_HOME"], "/home/agent/.codex")
        self.assertEqual(self.s["environment"]["CODEX_AUTH_DIR"], "/home/agent/.codex-auth")
        self.assertIn("./persistent/codex:/home/agent/.codex-auth:rw", self.s["volumes"])
        self.assertNotIn("/home/agent/.codex:", str(self.s["volumes"]))
        self.assertNotIn("persistent/codex/auth.json:/home/agent/.codex/auth.json", str(self.s["volumes"]))
        self.assertIn("CODEX_DIR", (ROOT / "scripts/setup.sh").read_text())
        self.assertIn("auth.lock", (ROOT / "scripts/verify.sh").read_text())
        self.assertIn("regular empty file:10001:600", (ROOT / "scripts/up.sh").read_text())
        self.assertIn("regular empty file:10001:600", (ROOT / "scripts/verify.sh").read_text())
        self.assertIn("auth-operation", (ROOT / "scripts/codex-wrapper.sh").read_text())

    def test_opencode_installed_with_notification_plugin(self):
        self.assertEqual(self.s["build"]["args"]["OPENCODE_VERSION"], "${OPENCODE_VERSION:-latest}")
        cfg = json.loads((ROOT / "config/opencode/opencode.json").read_text())
        self.assertFalse(cfg["autoupdate"])
        plugin = (ROOT / "config/opencode-v2/plugins/agent-notify.js").read_text()
        for v in ("session.idle", "Plugin.define", "agent-notify", '"opencode"'):
            self.assertIn(v, plugin)
        self.assertIn("opencode)", (ROOT / "scripts/agent-notify.sh").read_text())
        self.assertIn("opencode", (ROOT / "scripts/verify.sh").read_text())

    def test_up_preserves_existing_containers_unless_rebuild(self):
        up = (ROOT / "scripts/up.sh").read_text()
        for v in (
            "--rebuild|-r",
            "firewall.sh install",
            "docker compose ps -a -q workspace",
            "docker compose start",
            "docker compose pull dind",
            "docker compose build --pull --no-cache workspace",
            "docker compose up --no-build -d --force-recreate --remove-orphans",
        ):
            self.assertIn(v, up)

    def test_in_place_update_helpers(self):
        agent_update = (ROOT / "scripts/agent-update.sh").read_text()
        for v in ("@openai/codex@latest", "@anthropic-ai/claude-code@latest", "@opencode/cli@latest", "agy update", "--check"):
            self.assertIn(v, agent_update)
        help_res = subprocess.run(
            ["bash", str(ROOT / "scripts/agent-update.sh"), "--help"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(help_res.returncode, 0, help_res.stderr)
        self.assertIn("Usage: agent-update", help_res.stdout)
        update_pkgs = (ROOT / "scripts/update-packages.sh").read_text()
        self.assertIn("apt-get upgrade -y", update_pkgs)
        self.assertIn("agent-update", (ROOT / "scripts/verify.sh").read_text())
        self.assertIn("/home/agent/.npm-global", (ROOT / "scripts/verify.sh").read_text())

if __name__ == "__main__":
    unittest.main()
