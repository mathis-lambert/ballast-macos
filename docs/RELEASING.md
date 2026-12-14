# Releasing Ballast for Mac

Everything runs in GitHub Actions. You never sign, notarise or upload by hand.

| Workflow | Trigger | What it does |
| --- | --- | --- |
| `ci.yml` | every pull request, every push to `main` | actionlint, shellcheck, `swift format lint`, core tests, Debug build, French strings |
| `release.yml` | push to `main` | **nightly**: rolling pre-release `nightly`, replaced on every merge |
| `release.yml` | tag `vX.Y.Z-beta` or `vX.Y.Z-beta.N` | **beta**: pre-release |
| `release.yml` | tag `vX.Y.Z` | **stable**: release, marked latest |
| `release.yml` | manual run, target `appcast` | rebuilds and re-signs the feed only |

Each release job builds a universal Release, signs it with Developer ID and the hardened runtime, notarises and
staples the app and the disk image (`notarytool` with an App Store Connect API key), and publishes a GitHub release
with:

- `Ballast-<version>.dmg`, for people installing by hand;
- `Ballast-<version>.zip`, the archive Sparkle installs;
- `Ballast-<version>.dSYM.zip`, the debug symbols;
- `Ballast-<version>.appcast.json`, the archive's appcast entry (build number, size, EdDSA signature);
- `SHA256SUMS`.

Then the `appcast` job rebuilds the feed from every release that carries an entry, signs it with the Sparkle EdDSA
key and uploads it as `appcast.xml` to the release tagged `appcast`. The feed is rebuilt from scratch every time, so
a failed or skipped run is repaired by the next one.

## Versions and channels

| Channel | Tag | Version shown (`CFBundleShortVersionString`) |
| --- | --- | --- |
| stable | `v1.2.0` | `1.2.0` |
| beta | `v1.2.0-beta.2` | `1.2.0-beta.2` |
| nightly | (push to `main`) | `<MARKETING_VERSION>-nightly.<build>`, e.g. `1.3.0-nightly.57` |

- The version comes from the tag. For nightlies it comes from `MARKETING_VERSION` in the Xcode project, which is
  therefore the *next* version: bump it right after a stable release.
- The build number (`CFBundleVersion`) is the run number of `release.yml`. It only grows, whatever the channel, and
  it is what Sparkle compares. Don't rename `release.yml`: its run number would start again at 1 (if you must, set
  the new numbers above the old ones before the first release).
- One feed, Sparkle channels: stable items have no channel and reach everyone; beta items carry `beta`, nightly
  items `nightly`. In the app (Settings › Updates) **Stable** sees stable releases, **Beta** sees beta and stable,
  **Nightly** sees all three. Sparkle offers the highest build number among them. A copy that never chose a channel
  follows the channel of the build it was installed from (a stable download stays on Stable). Going back to Stable
  waits for a stable build newer than the installed one: Sparkle never downgrades.
- The feed keeps the last 5 stable, 3 beta and 1 nightly items (`scripts/appcast.py build --keep-*`).
- Debug builds and local `scripts/build.sh` builds never check for updates (`BallastUpdatesEnabled` is false; only
  `scripts/distribute.sh` turns it on).

## Publishing

```sh
# nightly: merge into main, nothing else.

# beta
git tag -a v0.2.0-beta.1 -m "Ballast for Mac 0.2.0 beta 1"
git push origin v0.2.0-beta.1

# stable
git tag -a v0.2.0 -m "Ballast for Mac 0.2.0"
git push origin v0.2.0
# then bump MARKETING_VERSION to the next version (0.3.0) in Ballast.xcodeproj, in a pull request

# rebuild the feed only (after deleting a release, for instance)
gh workflow run release.yml -f target=appcast
```

Check a release:

```sh
curl -fsSL "$FEED_URL" | head -40                        # the feed, with its signature comment at the end
spctl --assess --type execute --verbose=2 /Applications/Ballast.app
xcrun stapler validate /Applications/Ballast.app
```

Withdraw a release: `gh release delete vX.Y.Z --cleanup-tag --repo <updates repo>`, then rebuild the feed. Copies
that already installed it keep it.

## One-time setup

### 1. Where updates are served

Sparkle downloads the feed and the archives **anonymously**. Assets of a private repository need a token, so while
`mathis-lambert/ballast-macos` is private, releases must live in a public repository. Pick one, **before the first
release**: the feed URL is compiled into every copy, and moving it later takes a release on the old feed that points
to the new one.

- **This repository, made public**: nothing to configure.
- **A public companion repository** holding only the releases (the source stays private):

  ```sh
  gh repo create mathis-lambert/ballast-macos-updates --public --add-readme \
    --description "Releases and update feed of Ballast for Mac"
  gh variable set UPDATES_REPO --repo mathis-lambert/ballast-macos --body mathis-lambert/ballast-macos-updates
  ```

  and the `UPDATES_TOKEN` secret below.

The feed URL is then `https://github.com/<updates repo>/releases/download/appcast/appcast.xml` (override with the
`BALLAST_FEED_URL` variable if the feed is served elsewhere).

### 2. The `PROD` environment

Release jobs read their secrets from the `PROD` environment, which only `main` and `v*` tags may use: a pull request
or another branch can never reach the signing keys. (Environments in a private repository need GitHub Pro.)

```sh
REPO=mathis-lambert/ballast-macos
gh api -X PUT "repos/$REPO/environments/PROD" --input - <<'JSON'
{ "deployment_branch_policy": { "protected_branches": false, "custom_branch_policies": true } }
JSON
gh api -X POST "repos/$REPO/environments/PROD/deployment-branch-policies" -f name=main -f type=branch
gh api -X POST "repos/$REPO/environments/PROD/deployment-branch-policies" -f name='v*' -f type=tag
```

Adding required reviewers to `PROD` would also hold every nightly for approval; the branch and tag rules are the
protection.

### 3. Secrets and variables

Every command below reads the value from a file or a shell variable: nothing is printed, nothing lands in your
shell history. Run them from a folder outside the repository, and delete the files afterwards (keep the originals in
your password manager).

**Secrets** (`PROD` environment)

| Name | Content |
| --- | --- |
| `APPLE_CERTIFICATE_P12_BASE64` | the Developer ID Application certificate and its private key, as a base64 `.p12` |
| `APPLE_CERTIFICATE_PASSWORD` | the `.p12`'s password |
| `APPLE_API_PRIVATE_KEY` | the App Store Connect API key (`AuthKey_<id>.p8`, whole file) |
| `SPARKLE_PRIVATE_KEY` | the Sparkle EdDSA private key |
| `UPDATES_TOKEN` | only with a companion updates repository: a token that can publish releases there |

**Variables** (`PROD` environment, not secret)

| Name | Content |
| --- | --- |
| `APPLE_TEAM_ID` | the 10-character team ID (developer.apple.com › Account › Membership details) |
| `APPLE_API_KEY_ID` | the API key's ID |
| `APPLE_API_ISSUER_ID` | the issuer ID shown above the API keys list |
| `SPARKLE_PUBLIC_ED_KEY` | the Sparkle public key (base64, 32 bytes), compiled into the app |

**Variables** (repository level, optional): `UPDATES_REPO` (see 1), `BALLAST_FEED_URL`.

There is no keychain password secret on purpose: each run creates a throwaway keychain with a random password
(`openssl rand`), masked in the logs and deleted at the end of the job.

#### Developer ID certificate

Needs the Account Holder role of the Apple Developer Program. If you already have a Developer ID Application
certificate in your login keychain, export it from Keychain Access (My Certificates › the certificate, with its key
› Export › `.p12`, with the password generated below) and skip to `gh secret set`.

```sh
P12_PASSWORD=$(openssl rand -base64 24)
openssl req -new -newkey rsa:2048 -nodes -keyout developer-id.key -out developer-id.csr \
  -subj "/CN=Mathis Lambert/C=FR"
# developer.apple.com › Certificates › + › Developer ID Application (G2 Sub-CA) › upload developer-id.csr,
# download developerID_application.cer next to it, then:
openssl x509 -inform DER -in developerID_application.cer -out developer-id.pem
openssl pkcs12 -export -inkey developer-id.key -in developer-id.pem -out developer-id.p12 \
  -passout env:P12_PASSWORD -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1   # what `security` reads
base64 -i developer-id.p12 | gh secret set APPLE_CERTIFICATE_P12_BASE64 --env PROD --repo mathis-lambert/ballast-macos
printf '%s' "$P12_PASSWORD" | gh secret set APPLE_CERTIFICATE_PASSWORD --env PROD --repo mathis-lambert/ballast-macos
unset P12_PASSWORD
```

Keep `developer-id.p12` and its password in your password manager, then `rm developer-id.*`.

#### App Store Connect API key (notarisation)

App Store Connect › Users and Access › Integrations › App Store Connect API › Team Keys › + › name "Ballast CI",
access **Developer**. Download `AuthKey_<id>.p8` (possible once only), note the key ID and the issuer ID.

```sh
gh secret set APPLE_API_PRIVATE_KEY --env PROD --repo mathis-lambert/ballast-macos < AuthKey_XXXXXXXXXX.p8
gh variable set APPLE_API_KEY_ID --env PROD --repo mathis-lambert/ballast-macos --body XXXXXXXXXX
gh variable set APPLE_API_ISSUER_ID --env PROD --repo mathis-lambert/ballast-macos --body xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
gh variable set APPLE_TEAM_ID --env PROD --repo mathis-lambert/ballast-macos --body XXXXXXXXXX
```

#### Sparkle EdDSA keys

Sparkle's tools come with the package, after any build (`bash scripts/build.sh`):

```sh
SPARKLE=build/SourcePackages/artifacts/sparkle/Sparkle/bin
"$SPARKLE/generate_keys"                          # creates the key pair in your login keychain (once)
"$SPARKLE/generate_keys" -p | tr -d '\n' | gh variable set SPARKLE_PUBLIC_ED_KEY --env PROD --repo mathis-lambert/ballast-macos
"$SPARKLE/generate_keys" -x sparkle-private-key   # exports the private key to a file
gh secret set SPARKLE_PRIVATE_KEY --env PROD --repo mathis-lambert/ballast-macos < sparkle-private-key
rm sparkle-private-key
```

Losing the private key means installed copies can no longer be updated: keep it in your login keychain and in your
password manager.

#### `UPDATES_TOKEN` (companion repository only)

github.com › Settings › Developer settings › Fine-grained tokens › Generate: repository access **only**
`mathis-lambert/ballast-macos-updates`, permission **Contents: Read and write**, an expiry you will notice. Then:

```sh
gh secret set UPDATES_TOKEN --env PROD --repo mathis-lambert/ballast-macos   # paste the token at the prompt
```

#### Check

```sh
gh secret list --env PROD --repo mathis-lambert/ballast-macos
gh variable list --env PROD --repo mathis-lambert/ballast-macos
gh variable list --repo mathis-lambert/ballast-macos
```

Then merge into `main` (or `gh workflow run release.yml -f target=nightly`) and watch the first nightly.

## Files

- `.github/workflows/release.yml`: channels, credentials, GitHub release, feed.
- `scripts/distribute.sh`: version, build, signing, notarisation, stapling, DMG, appcast entry. Runs only in CI.
- `scripts/appcast.py`: the entry of one archive, and the feed built from the releases.
- `Ballast/AppUpdater.swift`: Sparkle in the app and the channel filter; `Config/Info.plist`: the Sparkle settings
  (signed feed required, archive verified before extraction, automatic checks on, automatic installs off).
