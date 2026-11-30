# Coder Server Setup – AI Agent Instructions

## Project

This repository contains the setup and maintenance automation for a
Coder server running on Debian 13.

The project manages:

- Docker
- Coder
- PostgreSQL
- Caddy
- Prometheus
- Grafana
- node-exporter
- UFW
- fail2ban
- unattended-upgrades
- backups
- update and reset procedures

## Critical rule

Never assume that a change is safe merely because it looks cleaner.

Infrastructure and security correctness take priority over code style.

## Security model

Treat Coder workspace users as untrusted.

Pay particular attention to:

- Docker socket access
- container-to-host isolation
- privilege escalation
- secrets
- SSH
- firewall rules
- publicly exposed ports
- TLS
- Caddy On-Demand TLS
- destructive operations

## Production safety

Never execute destructive operations against a production server.

Never:

- delete Docker volumes
- delete databases
- reset Coder
- modify SSH authentication
- modify firewall policy
- reboot a production server
- rotate production credentials

unless explicitly requested by the human operator.

## Secrets

Never commit:

- passwords
- API tokens
- private keys
- credentials
- .env files
- backup contents

Never print secrets unnecessarily.

## Change policy

Before changing infrastructure behavior:

1. Explain the current behavior.
2. Identify the problem.
3. Explain the proposed change.
4. Identify possible regressions.
5. Define a test.

Do not make unrelated changes.

## Idempotency

The setup must be safe to execute repeatedly.

Always consider:

- first run
- second run
- interrupted run
- partially completed run
- reboot
- failed package installation
- unavailable network
- existing configuration

## Backups

A successful backup file is not sufficient evidence of a successful backup.

Restore testing is required.

## Testing

Prefer:

- bash syntax checks
- ShellCheck
- Docker Compose validation
- configuration validation
- isolated VM testing
- idempotency testing
- backup restore testing

Never claim a test passed unless it was actually executed.

Commands used in this repo (run all after a change; expected result: every
test file prints `PASS` lines and exits 0, no `ROT:` line):

```bash
bash -n setup-coder.sh scripts/*.sh scripts/lib/*.sh tests/*.sh
shellcheck -S warning setup-coder.sh scripts/*.sh scripts/lib/*.sh tests/*.sh
bash -n tools/*.sh
shellcheck -S warning tools/*.sh
for f in tests/*.sh; do bash "$f" || echo "ROT: $f"; done
```

Full runs happen on the isolated test host, never on production:

```bash
rsync -a --delete --exclude .git --exclude 'session-*.md' ./ root@2.29.11.30:/root/coder-server-setup/
ssh root@2.29.11.30 'cd /root/coder-server-setup && ./setup-coder.sh'
```

Run the host setup twice (idempotency) and check acceptance greps:
`sshd -T` (passwordauthentication, permitrootlogin), `ufw status`
(ssh-DENY 172.16.0.0/12 sits above the allow, exactly once),
`iptables -S DOCKER-USER` (one DROP each for 10.0.0.0/8 and
192.168.0.0/16, no duplicates), `ss -tlnp | grep 3001`,
`ls /etc/cron.d/`, `systemctl list-timers coder-image-pull.timer`,
Prometheus alert-rule count.

Pitfalls learned here:

- Coder stores Terraform variable values per template and keeps them across
  pushes; the stored value beats the default in `main.tf`. Changing a limit
  leaves the workspace on the old one (2026-11-30: python at 1024 MB and sql
  at 1536 MB despite 4096 in the file). Push with `--variable name=value` or
  hardcode the value in the template. The templates now hardcode.
- `grep -c` exits 1 at zero matches; append `|| true` in assertions.
- When adding/removing test files or a `write_managed` target, update the
  counts quoted in README/docs in the same change.

## Documentation

Everything the operator or operations depends on lives in the docs at its
single source of truth, not only in the chat: open items with owner in
README „Offene Punkte – wer macht was", procedures in OPERATIONS/RESTORE,
decisions in SECURITY.

Agent operation (test host, deploy path, trust boundaries): [AGENTEN.md](AGENTEN.md).

Keep the docs focused and skimmable: current state, decisions, and where
to act; leave chronicles, chat transcripts, and session exports out.

Keep comments synchronized with actual behavior.

If a comment claims that software behaves a certain way, verify the claim before relying on it.

## AI workflow

During the review phase:

- do not modify production configuration
- do not directly rewrite the original script
- distinguish facts from assumptions
- document uncertainty
- prefer official upstream documentation for software behavior

The original script is the baseline until an explicit implementation step is approved.