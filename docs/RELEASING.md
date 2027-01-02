# Releasing Renn

A release is a signed, notarized DMG published directly on [`saisharan221/renn` Releases](https://github.com/saisharan221/renn/releases).

This link always downloads the newest full release:

**https://github.com/saisharan221/renn/releases/latest/download/Renn.dmg**

## Ship a release

Once setup is done, push a tag from an up-to-date `main`:

```sh
git tag v0.1.0 && git push origin v0.1.0
```

Or go to [Actions → Release macOS DMG](https://github.com/saisharan221/renn/actions/workflows/release.yml) → **Run workflow** and enter the version without the `v`.

GitHub runs the tests, then builds, signs, notarizes and publishes using GitHub's built-in `GITHUB_TOKEN` (no extra publishing token needed). If a test fails, nothing ships.

- A version with a hyphen, such as `v0.2.0-beta.1`, is published as a prerelease. Prereleases and drafts never change the download link above.
- A version can be published only once. To try again, delete the old release and its tag in `saisharan221/renn`, or use the next number.
- Every run also keeps its DMG for 14 days under **Artifacts** on the run's page.

Installed copies find the new version within a day and offer to update themselves. For that, a release needs a `v1.2.3` tag, `Renn.dmg` and `SHA256SUMS.txt`, all of which the workflow publishes, and the same Apple team as the version it replaces. A release signed by another team is refused by every copy out there.

To see the DMG window without signing anything, run `./scripts/build-dmg.sh` and open `dist/Renn-preview.dmg`. Its background, icon positions and size come from `scripts/dmg-layout.swift`.

## Sai's setup (15 seconds)

1. Invite your friend as a collaborator on [`saisharan221/renn`](https://github.com/saisharan221/renn/settings/access). That's it — no personal access token is needed.

## Friend's setup

Pick one:

- **Option A:** GitHub signs every release. Five minutes, once. Your certificate is stored as an encrypted GitHub secret, and anyone who can push to `renn` can run a workflow that signs with it.
- **Option B:** you sign on your own Mac. The certificate never leaves it, but you run every release yourself.

Both need a **Developer ID Application** certificate. In Keychain Access → **login** → **My Certificates**, look for `Developer ID Application: Your Name (TEAMID1234)` with a private key under it. If there isn't one, the Apple Developer account holder can create it in Xcode → **Settings** → **Accounts** → **Manage Certificates** → **+**.

### Option A: GitHub Actions

**1. Export the certificate.** In **My Certificates**, right-click the `Developer ID Application` certificate → **Export**. Save it as `renn-cert.p12` on your Desktop and set a strong password. Select only that one certificate.

**2. Create an API key.** In [App Store Connect → Users and Access → Integrations](https://appstoreconnect.apple.com/access/integrations/api), under **Team Keys**, click **+**. Name it `Renn notarization` and give it the **Developer** role. This needs an Account Holder or Admin, and it must be a team key, not an individual one. Download the `.p8` file; Apple lets you do that only once.

**3. Save the secrets.** In Terminal, with the [GitHub CLI](https://cli.github.com) installed and logged in (`gh auth login`):

```sh
gh repo clone saisharan221/renn && cd renn
./scripts/setup-signing.sh
```

It asks for the two files, which you can drag into the window, the password and two IDs. It checks everything on your Mac before it uploads anything, then offers to start the test in step 4. With `--dry-run` it only checks.

**Or save them by hand.** These five go in `saisharan221/renn`:

| Secret | Value |
| --- | --- |
| `APPLE_CERT_P12_BASE64` | `base64 -i ~/Desktop/renn-cert.p12 \| pbcopy`, then paste |
| `APPLE_CERT_PASSWORD` | The password from step 1 |
| `APPLE_API_KEY_P8_BASE64` | `base64 -i ~/Downloads/AuthKey_XXXXXXXXXX.p8 \| pbcopy`, then paste |
| `APPLE_API_KEY_ID` | **Key ID**, next to the key in App Store Connect |
| `APPLE_API_ISSUER_ID` | **Issuer ID**, above the list of keys |

Paste them on the [New secret](https://github.com/saisharan221/renn/settings/secrets/actions/new) page. If GitHub doesn't show you that page, collaborators can set them from Terminal with the [GitHub CLI](https://cli.github.com) instead:

```sh
base64 -i ~/Desktop/renn-cert.p12 | gh secret set APPLE_CERT_P12_BASE64 --repo saisharan221/renn
base64 -i ~/Downloads/AuthKey_XXXXXXXXXX.p8 | gh secret set APPLE_API_KEY_P8_BASE64 --repo saisharan221/renn
# These three ask for the value:
gh secret set APPLE_CERT_PASSWORD --repo saisharan221/renn
gh secret set APPLE_API_KEY_ID --repo saisharan221/renn
gh secret set APPLE_API_ISSUER_ID --repo saisharan221/renn
```

Never send these by chat or email. The workflow finds your signing identity in the certificate, so there is nothing else to enter.

**4. Test without publishing.** On [Release macOS DMG](https://github.com/saisharan221/renn/actions/workflows/release.yml), click **Run workflow**, enter `0.1.0` and tick **dry_run**. Or:

```sh
gh workflow run release.yml --repo saisharan221/renn -f version=0.1.0 -f dry_run=true
```

When it's green, download the DMG from the run's **Artifacts** and open it. Then delete `renn-cert.p12` from your Desktop and keep the `.p8` somewhere safe.

### Option B: your own Mac

**Once:** create an [app-specific password](https://account.apple.com/account/manage), then save it in your Keychain. The command asks for it:

```sh
xcrun notarytool store-credentials renn --apple-id "you@example.com" --team-id "TEAMID1234"
```

**Every release**, from an up-to-date `main` of `renn`:

```sh
export VERSION=0.1.0

swift test &&
DEVELOPER_ID="Developer ID Application: Your Name (TEAMID1234)" NOTARY_PROFILE=renn ./scripts/notarize-dmg.sh &&
gh release create "v$VERSION" --repo saisharan221/renn --title "Renn $VERSION" \
  --notes "Signed and notarized by Apple. Requires macOS 14 or later on Apple silicon." \
  "dist/Renn-$VERSION.dmg" dist/Renn.dmg dist/SHA256SUMS.txt
```

Add `--prerelease` for a beta. Notice `gh release create` pushes tag `v$VERSION` to `renn`, which would also trigger the tag workflow unless you publish to a draft or use Option A.

## If something fails

- **Missing repository secrets:** the error lists the ones to add.
- **No valid Developer ID Application certificate:** the export had the wrong certificate, no private key, or an expired one. Export again from **My Certificates**.
- **Notarization says `Invalid`:** copy the submission `id` from the output and ask Apple why:

  ```sh
  xcrun notarytool log <id> --key AuthKey_XXXXXXXXXX.p8 --key-id <key-id> --issuer <issuer-id>
  # Option B:
  xcrun notarytool log <id> --keychain-profile renn
  ```

## Switch to Sai's own Apple Developer account

1. Follow Option A with Sai's account and replace all five `APPLE_*` secrets.
2. Do a dry run, then tag the next release.
3. Tell users in the release notes: macOS ties permissions to the signing team, so after this one update they must allow Renn again under **System Settings → Privacy & Security** for **Screen Recording** and **Accessibility**. If Renn is already listed but doesn't work, remove it with **−** and add it again. Later updates keep the permissions.

Your friend can then delete the API key in App Store Connect. They shouldn't revoke the certificate: that can stop already downloaded copies of Renn from opening.
