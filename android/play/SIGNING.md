# Signing — upload key generation and storage

Instructions only; no key has been generated. Do this once, on a
trusted machine, when the owner gives the go.

## Model: Play App Signing

Enrol in **Play App Signing** (default for new apps). Google holds the
app signing key; you hold an **upload key** that signs the AAB you
upload. If the upload key is ever lost or compromised, Google can
reset it after identity verification — annoying, not fatal. Losing
both the keystore and its passwords with no backup is still the
failure to avoid.

## Generate the upload key

Requires a JDK (`keytool`). Run interactively so passwords are typed
at prompts, never on the command line or in shell history:

```bash
keytool -genkeypair -v \
  -keystore stage-upload.jks \
  -alias stage-upload \
  -keyalg RSA -keysize 2048 \
  -validity 10000
```

- Validity 10,000 days (~27 years) — Play requires the certificate to
  be valid well beyond Oct 22, 2033; a short validity will be rejected.
- Name/org fields: use Harbor Wash LLC details. These appear in the
  certificate; keep them business details, not personal ones.
- Use a long, unique keystore password and key password (same or
  different — record both). Generate them in the password manager.

Record the certificate fingerprint for future verification:

```bash
keytool -list -v -keystore stage-upload.jks -alias stage-upload
```

Save the SHA-1/SHA-256 fingerprints (not secret) with the release
records; they are needed for e.g. Google API/OAuth configuration.

## Storage rules

- [ ] Keystore file stored **outside this repo**, never committed —
      not even to a private repo, not in chat, not in email.
- [ ] Passwords in the owner's password manager; keystore backed up
      in at least two places (e.g. password-manager attachment +
      encrypted offline copy). Test that a backup copy opens
      (`keytool -list`) before first upload.
- [ ] CI signing (if used): keystore as a base64-encoded CI secret,
      passwords as separate secrets, decoded only in the release job,
      never printed. Local release builds are fine at this scale and
      avoid putting the key in CI at all — prefer local until there
      is a reason not to.
- [ ] `.gitignore` covers `*.jks`, `*.keystore`, `keystore.properties`
      in the Android project (verify; do not assume).
- [ ] Only the owner (and anyone he explicitly trusts with releases)
      has the keystore + passwords. Play Console access is granted
      per-person with roles — never share the account password instead.

## If something goes wrong

- **Upload key lost/compromised:** Play Console → Setup → App
  integrity → request upload key reset; generate a new keypair as
  above and upload the new certificate. Existing installs are
  unaffected because Google re-signs with the app signing key.
- **Keystore accidentally committed/pushed:** treat as compromised —
  reset the upload key as above; deleting the file from git history
  does not un-publish it.
