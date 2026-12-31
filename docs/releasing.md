# Releases

The first section explains the version numbers. The others are for maintainers of
this repository.

## Versions

A file in [versions/](../versions) pins each supported major version of
PostgreSQL. A release is one PostgreSQL version and one build of it, and its tag
is `<VERSION>-<BUILD>`, such as `19.0-1`.

- Each major version of PostgreSQL has its own releases.
- `BUILD` starts at 1 for every PostgreSQL version. It goes up when the same
  source is published again.
- Releases are immutable. A published version never changes.
- GitHub marks the highest version as the latest release.

Dependency tools must know that the last number is a build and not a prerelease.
For [Renovate](https://docs.renovatebot.com/modules/versioning/regex/):

```json
{
  "packageRules": [
    {
      "matchPackageNames": ["jimeh/postgres-minimal"],
      "versioning": "regex:^(?<major>\\d+)\\.(?<minor>\\d+)-(?<patch>\\d+)$"
    }
  ]
}
```

## Publish a release

**Merging a change of a version file into `main` publishes a release.** Nothing
else does.

- A new minor version of PostgreSQL comes as a pull request, see
  [updates.md](updates.md). Merge it when its checks have passed.
- To publish the same PostgreSQL version again, for example after a fix of the
  build, raise `BUILD` in its version file. A pull request with a new version of a
  library must do this in every version file that does not get a new `VERSION`.
  Other changes of the build can wait for the next version.

The release workflow runs on every push to `main`. It looks for pinned versions
without a published release, builds and tests them again for every system and
architecture, signs the archives for macOS, and publishes one after the other. When
nothing is missing, it does nothing. Do not merge anything else until it is done,
see below.

A release has the archives of all four targets, `linux-x64`, `linux-arm64`,
`macos-arm64`, and `macos-x64`. If one of them fails, nothing is published.

To try the workflow without publishing, start it by hand from another branch. It
builds and tests all versions and keeps the files at the run for seven days. The
archives for macOS have an ad hoc signature then, and need no secret:

```bash
gh workflow run release.yml --ref my-branch
```

To also try the signing, add `--field sign=true`. The
[environment](#signing-for-macos) must allow the branch for this, so allow it with
`mise run setup:signing my-branch`, and run `mise run setup:signing` afterwards to
remove it.

## Repair a failed release

Fix the cause. If the fix is not a change in `main`, which starts the workflow
again, start it by hand:

```bash
gh workflow run release.yml --ref main
```

It finds what is still missing. It uses the draft that a failed run left, and
replaces all its files. Some failures need a person:

| Message                                    | What to do                                                                        |
| ------------------------------------------ | --------------------------------------------------------------------------------- |
| The tag exists without a published release | Raise `BUILD`. GitHub does not allow the tag of a deleted immutable release again |
| More than one draft                        | Delete the drafts, and start the workflow again                                   |
| Published, but not immutable               | Enable immutable releases, and raise `BUILD`                                      |
| Published, but with other files            | An earlier run published it. Raise `BUILD` if its files are wrong                 |
| A newer version is already published       | `main` pins an older version than a release. Pin a newer one                      |
| Not the newest commit of `main`            | The run of the newest commit publishes. Start one if there is none                |
| The tag does not point at the commit       | Raise `BUILD`                                                                     |

When the job `sign` fails, its log has one of these messages:

| Message                                           | What to do                                                                                                                  |
| ------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------- |
| These values are empty                            | Set them in the environment `macos-signing`, not for the whole repository. Check that the environment allows the branch     |
| Not exactly one valid certificate                 | The certificate has expired, or has another type or team. Replace it, see [below](#signing-for-macos)                       |
| Apple did not notarize the archives, `Invalid`    | The log of Apple follows, and names each file and its problem. Fix the build                                                |
| Apple did not notarize the archives, other status | Apple did not answer within 45 minutes, or refused the key. The output of `notarytool` follows. Try again, or check the key |
| Does not have the right signature                 | The service of Apple for timestamps can be the reason. Run the failed jobs again                                            |

"Re-run failed jobs" is enough when the cause was outside of this repository. It
uses the archives that the run already built.

Only a run of the newest commit of `main` publishes, so that nothing replaced or
fixed since then becomes a release. So a run fails if anything is merged while it
builds, and the next run builds again.

A broken release cannot be repaired in place. Publish a new build, and say in the
notes of the old release what is wrong with it.

## Add a major version

1. Add `versions/<major>.env` with `VERSION`, `BUILD=1`, and the checksum from
   postgresql.org.
2. Compare the options of `configure` with the last major version. Turn off new
   ones that need a library and are on by default.
3. Look for new code from others in PostgreSQL's source, and add it to
   `build/notices`. The build only finds files that are gone.
4. Run `mise run build <major>` and `mise run test <major>`, for Linux and for
   macOS.
5. Add a test of `pg_upgrade` from every older major version. Today the tests
   only upgrade a version to itself, because there is only one. CI builds each
   major version in its own job, so this test needs a job that has both archives.
6. Update the table and the badge in the README.

To stop support for a major version, delete its file. Its releases stay.

## Setup of the repository

Releases need these settings:

1. Enable immutable releases. Without them, publishing fails.
2. Allow only squash merging, with the title of the pull request as the message.
   Release notes list these titles.
3. Protect `main`:
   - Require the check `ci`. It is the only one that always runs.
   - Require branches to be up to date before merging. Otherwise two pull requests
     can raise `BUILD` to the same number, and the second one gives no release. CI
     fails on `main` if that happens to a library. Then raise `BUILD` again.
   - Require signed commits if you want. The commits of the daily update are signed.
     Contributors have to sign theirs too, because unsigned commits also block a
     squash merge.

The daily update of PostgreSQL and the monthly update of the tools also need a GitHub
App, because CI does not run for pull requests that the default token of a workflow
opens:

1. Use a GitHub App that you have, or create one. It needs read and write
   permission for contents, issues, and pull requests. The update of the tools also
   needs commit statuses and workflows. Other permissions do no harm, because the
   workflows ask only for what they need.
2. Install the App in this repository. It can be installed in others too, because
   the tokens of the workflows are only for this one.
3. Create the environment `update-postgresql` in the settings of the repository.
   Both updates use it:
   - Limit it to selected branches, and add only the branch `main`. The private key
     works for every repository that has the App, so no other branch may read it.
   - Do not add required reviewers or a wait timer, or the daily run waits for
     them.
4. In this environment, set the variable `RELEASE_BOT_CLIENT_ID` to the client ID of
   the App, and the secret `RELEASE_BOT_PRIVATE_KEY` to a private key of it. Do not
   set them for the whole repository.

Create the environment before the workflow runs for the first time. Otherwise
GitHub creates it without the limit to `main`. In a private repository, this needs
GitHub Pro or Team.

Releases need neither the App nor this environment, but one of their own.

## Signing for macOS

Releases need a membership in the Apple Developer Program. The job `sign` has the
secrets, and it never runs a program that the build made. Create the environment
`macos-signing` in the settings of the repository:

- Limit it to selected branches, and add only the branch `main`.
- Do not add required reviewers or a wait timer, or every release waits for them.

Create it before the first release that needs it. Otherwise GitHub creates it
without the limit to `main`, and the release fails, because the values are empty.

It has these values. Do not set them for the whole repository:

| Name                         | Kind     | Value                                                                                           |
| ---------------------------- | -------- | ----------------------------------------------------------------------------------------------- |
| `MACOS_CERTIFICATE`          | Secret   | A certificate of the type Developer ID Application with its key, as a `.p12` file in Base64     |
| `MACOS_CERTIFICATE_PASSWORD` | Secret   | The password of the `.p12` file. It cannot be empty                                             |
| `NOTARY_KEY`                 | Secret   | The text of the `.p8` file of a team key for the App Store Connect API, with the role Developer |
| `NOTARY_KEY_ID`              | Variable | The ID of this key                                                                              |
| `NOTARY_ISSUER_ID`           | Variable | The issuer ID, which App Store Connect shows above the keys                                     |
| `APPLE_TEAM_ID`              | Variable | The ID of the team, ten characters. The certificate must belong to it                           |

`mise run setup:signing` creates or updates all of this from an item in 1Password.
It needs [1Password CLI](https://www.1password.dev/cli/get-started), and `gh` with
an account that manages the repository. `SIGNING_ITEM` has the names or IDs of the
vault and the item:

```bash
SIGNING_ITEM="op://vault/item" mise run setup:signing
```

Then only `main` may use the environment. Branches after the command may use it
too, until the next run without them. The item has these fields and files, in any
section:

| Field or file                  | Value                        |
| ------------------------------ | ---------------------------- |
| `developer-id-application.p12` | `MACOS_CERTIFICATE`          |
| `p12-password`                 | `MACOS_CERTIFICATE_PASSWORD` |
| `notary-key.p8`                | `NOTARY_KEY`                 |
| `notary-key-id`                | `NOTARY_KEY_ID`              |
| `notary-issuer-id`             | `NOTARY_ISSUER_ID`           |
| `team-id`                      | `APPLE_TEAM_ID`              |

A reusable workflow gets a secret of an environment only if every caller names it.
So a new secret must be in [release.yml](../.github/workflows/release.yml) and in
[release-version.yml](../.github/workflows/release-version.yml). Otherwise it is
empty.

**The certificate expires.** Published archives keep working after that, because
their signatures have a timestamp of Apple. New releases fail until the environment
has a new certificate. Do not revoke the old one, unless somebody else has its key,
because macOS then refuses what it signed.

## Runners for macOS

The builds use the runners with macOS 15, and the newest macOS of each architecture
only runs a test. **GitHub removes the images of macOS 15 on 29 November 2027.**
Before that, move the builds in [build.yml](../.github/workflows/build.yml), and the jobs
`sign` and `test-signed` in
[release-version.yml](../.github/workflows/release-version.yml), to a newer one, and
change the versions that the documents call tested. macOS 26 is the last version
for Intel. The oldest version that the archives support does not depend on the
runner. [build/macos/common.sh](../build/macos/common.sh) sets it.
