# Updates

The first sections describe the daily update of PostgreSQL and the libraries. The
[tools of this repository](#tools-of-this-repository) have an update of their own.

The command [cmd/update-postgresql](../cmd/update-postgresql) runs every day. It
opens a pull request when PostgreSQL has a new minor version, or a library in the
archives has a new version. It never merges. A person reviews and merges the pull
request, and that publishes a release.

To see what the command would do now, without any change, log in with the GitHub
CLI and run:

```bash
mise run update:postgresql
```

The daily run needs the
[GitHub App and its environment](releasing.md#setup-of-the-repository).

## When a version is ready

Every version waits three days. The option `-min-age-days` changes this number.

### PostgreSQL

- The latest versions and the days of their releases come from
  <https://www.postgresql.org/versions.json>.
- Three full days must have passed since the end of that day, in UTC. In this time
  others find problems, and PostgreSQL can withdraw a version.
- Three days must also have passed since the source file last changed on the
  download server, so a replaced file waits again.
- The file must have the checksum that postgresql.org publishes.

The dates on the download server do not count as the release, because PostgreSQL
uploads its files some days earlier, and does not release all of them.

### Libraries

[build/libraries](../build/libraries) has a line for each one: its name, its
repository on GitHub, the tag of the release, and the checksum of the source.

- Versions, dates, and checksums come from the releases on GitHub. A version is
  ready three days after its release, or after the last change of its file. If the
  file or its checksum is missing then, the archives keep the older version. The
  run proposes everything else, and then fails, so that somebody notices.
- OpenSSL stays on its branch, such as 3.5, because only some branches have long
  support. To move to another one, change its line by hand. The support of 3.5
  ends on 8 April 2030.
- A new version of a library gives every major version of PostgreSQL a new release,
  so that a security fix does not wait for the next PostgreSQL. For this, `BUILD`
  goes up, or `VERSION` if PostgreSQL has a new version at the same time. CI
  requires this too.

## The pull request

There is one pull request for everything, from the branch `update-postgresql`. For
a new PostgreSQL, it sets the new `VERSION` and `SHA256`, and `BUILD=1`. For a new
library, it changes the line of the library and raises `BUILD` in the other
version files.

Every run compares it with what it should be now:

- It replaces the branch, the title, or the text if they are wrong. The branch
  stays as it is when only `main` moved, unless they conflict.
- A newer version that is ready replaces an older one, also if the checks of the
  pull request failed.
- It closes the pull request and deletes the branch when nothing is ready any
  more. This happens when a version is withdrawn, its unchanged source is
  published again, or it has a newer version that is still too young. A comment says
  why.
- If a person closed the pull request, it stays closed until another version or
  another source is ready. Open it again to continue with it. A pull request with
  commits of a person is different: after closing it and deleting the branch, the
  next run opens a new one.

GitHub makes the commit of the branch and signs it as the App, so that rules for
signed commits accept it. The run fails if GitHub did not sign it, and then the
branch stays as it was.

It leaves the work of people alone. If the branch has a commit from somebody
else, or somebody else opened the pull request, it changes neither. The run fails
if they do not propose the right versions.

The settings of the repository require a branch that is up to date with `main`.
Use "Update branch" only right before merging, and choose "Update with merge
commit". It adds a commit of a person, so the command does not change the branch
after that. "Update with rebase" can remove the signature of the commit. If that
happened, sign the commit yourself and push it to the branch.

## When a run fails

A run reads and checks everything before it changes something. If it fails after
that, for example because GitHub does not answer, the next run continues. These
failures need a person:

- `main` or the branch pins a version with another checksum than the published
  one. Somebody replaced the source, so find out why before you use it. For the
  branch, then close the pull request and delete the branch. The new source
  comes in a new pull request when it is ready.
- `main` pins a version that is not published any more.
- The newest version of a library has no source file with the usual name, or no
  checksum. Other updates go on. A later version can have the file again, or ask
  the project for it.
- A person changed the branch, and the versions there are wrong.
- GitHub did not sign the commit, or gave it another author. Check that the workflow
  uses the token of the App.
- postgresql.org gives an unexpected answer, such as a release date in the
  future.

## New major versions

The command opens one issue when PostgreSQL has a major version that is higher
than all that are built here. It does so only once, also if somebody closes the
issue. [releasing.md](releasing.md#add-a-major-version) describes how to add it.

## Tools of this repository

The workflow [update-tools.yml](../.github/workflows/update-tools.yml) runs on the
first day of every month. It uses [Renovate](https://docs.renovatebot.com) and opens
up to two pull requests, from branches that begin with `update-tools/`:

- One updates `mise.lock` with new versions of the tools, such as Go and the
  linters.
- The other updates the versions of Mise and of Renovate itself. The version of Mise
  is in several files, and must be the same in all of them, because an older Mise
  cannot always read the lockfile of a newer one.

Every version waits seven days, unless Mise cannot find the day of its release. The
workflow fails if Renovate has a problem or only a warning. Neither pull request changes an archive, so merging
them does not publish a release. Dependabot updates the actions and the container
images.

`mise.toml` has only the beginning of each version, such as `2` or `1.27`. The
workflow stays within that, so nothing proposes golangci-lint 3 or Go 1.28.
`mise outdated --bump` shows such versions. To use one, change `mise.toml` and run
`mise lock`. CI only installs what `mise.lock` has.

To update the tools now, start the workflow by hand:

```bash
gh workflow run update-tools.yml
```

## After 60 days without activity

GitHub disables scheduled workflows in a public repository after 60 days without
activity, and sends a mail before. PostgreSQL has new minor versions about every
three months, so this can happen. To enable the workflows again, use their pages below
"Actions" or these commands:

```bash
gh workflow enable update-postgresql.yml
gh workflow enable update-tools.yml
```
