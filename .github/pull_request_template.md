## Summary

<!-- What changes and why, for a reviewer who has not seen the branch. Link issues with "Closes #N". -->

## Architecture

<!-- Which modules change (packages, App/Model, App/Views, helper, workflows) and how the pieces fit. -->

## Checklist

<!-- Changes to the C++/Qt app (main) use its own gates instead: scripts/test.sh and scripts/release-checks.sh. -->

- [ ] Changelog fragment in `changelog.d/` (`scripts/changelog.py new …`), or the `skip-changelog` label
- [ ] Unit tests for new logic; `scripts/test-swift.sh` passes (counts: …)
- [ ] UI changes: `scripts/test-ui.sh` passes locally
- [ ] Live verification in the installed Release build (what was observed: …)
- [ ] No regressions: the full suites pass, nothing newly skipped
- [ ] Resources (`scripts/measure-resources.sh 60`, before → after): CPU …% / RSS … MB
- [ ] Tests never touch the real library, cache, settings or Keychain
