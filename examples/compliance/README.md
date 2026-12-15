# Example compliance rules

A working rulebook and code rules folder for `appitool compliance check`. appitool ships no rules of its own; point it at these folders, or copy them into your own repository and change what your apps need.

```bash
# From a clone of this repository
appitool compliance check --rulebook examples/compliance/rulebook --code-rules examples/compliance/code-rules

# Straight from GitHub, pinned to the release tag of the appitool you run (v<version>, such as v1.2.0)
appitool compliance check \
  --rulebook https://github.com/appibara-ltd/appitool/tree/v<version>/examples/compliance/rulebook \
  --code-rules https://github.com/appibara-ltd/appitool/tree/v<version>/examples/compliance/code-rules
```

The same values work in `APPITOOL_COMPLIANCE_RULEBOOK` and `APPITOOL_COMPLIANCE_CODE_RULES`, or as `rulebook` and `codeRules` in `.compliance.json`.

## What is here

- `rulebook/`: one rule per `.yaml` file, and `version.json`. Each rule gives a guideline, a severity (`block` or `warn`), the kinds of check that answer to it and a fix. `history` entries use placeholder app and account names.
- `code-rules/`: what the code checker reads for React Native, Expo and Flutter apps.
  - `signals.yaml`: code shapes worth a look, as JavaScript regular expressions (review mode, hidden code, paywall tricks, capability calls).
  - `capabilities.yaml`: which packages, pods and Info.plist keys mean which capability, Expo plugin options, and background modes.
  - `privacy-manifest.yaml`: Apple's Required Reason API categories and the packages that use them.
  - `commonly-used-sdks.yaml`: Apple's list of commonly used third-party SDKs (ITMS-91061).
  - `apple-fonts.yaml`: a snapshot of Apple's system fonts list. Generated: run `mise run apple-fonts` instead of editing it; a weekly workflow refreshes it.

Every rule, signal and capability is listed in the docs: [Example rulebook and code rules](https://appitool.appibara.com/guide/compliance-examples). The file formats are described in [compliance check](https://appitool.appibara.com/commands/compliance#rulebook). After changing a file here, run `node docs/scripts/generate-compliance-examples.mjs` to update that page (the docs build also runs it).
