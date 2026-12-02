# Coder Server Setup – Agent Instructions

This repo sets up and maintains Coder on Debian 13. Infrastructure and
security correctness take priority over style. Treat workspace users as
untrusted. Check Docker socket access, host isolation and privileges,
secrets, SSH, firewall rules, published ports, and On-Demand TLS.

## Production and secrets

Use the isolated Hetzner host for full setup, reset, and restore tests;
use synthetic data. See [AGENTEN.md](AGENTEN.md) for SSH/tunnels, Coder CLI
access to school production, release, and cleanup. Production writes
require an explicit operator request. Never delete volumes or databases,
reset Coder, change SSH authentication or firewall policy, reboot, or
rotate production credentials on your own. The operator commits and pushes.

Keep passwords, tokens, private keys, `.env`, credentials and backup
contents out of Git and shared output. Use the pseudonymized
[diagnostic tool](tools/README.md#pseudonymisierte-diagnose) for reports.

## Changes

Before changing infrastructure behavior, state the current behavior, the
problem, the change, possible regressions, and the test. Keep scope tight.
During review the original script is the baseline; rewrite it only after
approval to implement. Distinguish facts from assumptions and use upstream
documentation to verify software behavior, including claims in comments.

Preserve idempotency on first run, re-run, interruption, reboot, failed
package installs, network failure, and existing/partial configuration.
Verify backups with a [restore](RESTORE.md).

## Tests

Run all local checks after a change. Each test file should exit 0 with
`PASS` lines and no `ROT:`. Report only tests actually run.

```bash
for f in setup-coder.sh scripts/*.sh scripts/lib/*.sh tests/*.sh tools/*.sh; do
  bash -n "$f" || exit 1
done
shellcheck -S warning setup-coder.sh scripts/*.sh scripts/lib/*.sh tests/*.sh tools/*.sh
for f in tests/*.sh; do bash "$f" || echo "ROT: $f"; done
```

Validate Compose and generated config; run the host setup twice on
Hetzner and check the [acceptance list](AGENTEN.md#4-setup-und-templates-testen)
for infrastructure changes. A `grep -c` assertion needs `|| true` to
handle zero matches. Changing test-file or `write_managed` target counts
also requires updating any quoted counts.

## Documentation

Put open items with owners in [README.md](README.md#offene-punkte--wer-macht-was),
procedures in [OPERATIONS.md](OPERATIONS.md) or [RESTORE.md](RESTORE.md),
and security decisions in [SECURITY.md](SECURITY.md). Keep a single source
for each procedure; keep chronicles and raw session exports out.

For workspace resource limits, see the
[template README](https://github.com/MaximilianHertenstein/coder_templates/blob/main/README.md#ressourcenlimits):
Coder persists Terraform variable values across pushes; a new default
does not replace a stored value.
