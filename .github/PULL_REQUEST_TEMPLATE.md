## Summary
Briefly describe what changed and link the related issue(s).

## Verification
Record exact commands run and their exit statuses:

- [ ] `swift build`
- [ ] `swift test`
- [ ] `sh scripts/bundle.sh "$(mktemp -d)"`

## Checklist
- [ ] No secrets, prompts, or private documents committed or logged
- [ ] Mutating Mac actions still require native, one-use user confirmation
- [ ] New user-facing strings added to `Sources/FreeJumpApp/Resources/Localizable.xcstrings` (`en` and `vi`)
- [ ] Docs updated if user-facing behavior changed
