# `appitool attestation`

Manages keys for build provenance attestations: the private key that [`flow --attest --attest-key`](/commands/flow#signing-with-a-private-key-attest-key) signs with, and the public key that [`verify --key`](/commands/verify#key-signed-attestations) checks against.

## Synopsis

```bash
appitool attestation keys create [options]
```

---

## `appitool attestation keys create`

Creates an ECDSA P-256 key pair with swift-crypto (no OpenSSL needed):

- `<name>.pem`: the private key (PKCS #8 PEM), written with mode `600` so only you can read it. Keep it secret: store it as a CI secret such as `APPITOOL_ATTEST_KEY` and never commit it.
- `<name>.pub.pem`: the public key, which you share with whoever verifies your attestations.

The command also prints the public key and its hint, the value bundles signed with this key carry in `verificationMaterial.publicKey.hint`. It never uploads the key anywhere.

### Options

| Option | Default | Description |
|:---|:---|:---|
| `-o, --output <dir>` | `.` | Directory to write the key files to (created if missing). |
| `-n, --name <name>` | `attest-key` | Base name of the key files: `<name>.pem` and `<name>.pub.pem`. |
| `--force` | `false` | Overwrite existing key files. Without it, the command fails if either file exists. |

### Examples

```bash
# Create attest-key.pem and attest-key.pub.pem in ./keys
appitool attestation keys create -o ./keys

# Store the private key as a GitHub Actions secret, then delete the local copy
gh secret set APPITOOL_ATTEST_KEY < ./keys/attest-key.pem
rm ./keys/attest-key.pem

# Verify an attestation signed with it
appitool verify -f MyApp.ipa --bundle MyApp.ipa.sigstore.json --key ./keys/attest-key.pub.pem -b com.acme.myapp -d adhoc
```
