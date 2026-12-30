# Updates of PostgreSQL

The command [cmd/update-postgresql](../cmd/update-postgresql) runs every day. It
opens a pull request when PostgreSQL has a new minor version. It never merges.

```bash
mise run update:postgresql
```

prints what it would do now, and changes nothing. This needs the GitHub CLI with
a login.

## When a version is ready

- The latest versions and the days of their releases come from
  <https://www.postgresql.org/versions.json>.
- Three full days must have passed since the end of that day, in UTC. In this time
  others find problems, and PostgreSQL can withdraw a version.
- Three days must also have passed since the source file last changed on the
  download server, so a replaced file waits again.
- The file must have the checksum that postgresql.org publishes.

The dates on the download server do not count as the release, because PostgreSQL
uploads its files some days earlier, and does not release all of them.

`-min-age-days` changes the three days.

## The pull request

There is one pull request for all major versions, from the branch
`update-postgresql`. It sets the new `VERSION` and `SHA256`, and `BUILD=1`.

Every run compares it with what it should be now:

- It replaces the branch, the title, or the text if they are wrong. The branch
  stays as it is when only `main` moved, unless they conflict.
- A newer version that is ready replaces an older one, also if the checks of the
  pull request failed.
- It closes the pull request and deletes the branch when nothing is ready any
  more. This happens when PostgreSQL withdraws a version, publishes the same
  source again, or has a newer version that is still too young. A comment says
  why.
- If a person closed the pull request, it stays closed until another version or
  another source is ready. Open it again to continue with it. A pull request with
  commits of a person is different: after closing it and deleting the branch, the
  next run opens a new one.

It leaves the work of people alone. If the branch has a commit from somebody
else, or somebody else opened the pull request, it changes neither. The run fails
if they do not propose the right versions.

## When a run fails

A run reads and checks everything before it changes something. If it fails after
that, the next run continues. These failures need a person:

- `main` or the branch pins a version with another checksum than the published
  one. Somebody replaced the source, so find out why before you use it. For the
  branch, then close the pull request and delete the branch. The new source
  comes in a new pull request when it is ready.
- `main` pins a newer version than the published one, so PostgreSQL withdrew it.
- A person changed the branch, and the versions there are wrong.
- postgresql.org gives an unexpected answer, such as a release date in the
  future.

## New major versions

The command opens one issue when PostgreSQL has a major version that is higher
than all that are built here. It does so only once, also if somebody closes the
issue. [releasing.md](releasing.md#add-a-major-version) describes how to add it.

## After 60 days without activity

GitHub disables scheduled workflows in a public repository after 60 days without
activity, and sends a mail before. PostgreSQL has new minor versions about every
three months, so this can happen. Enable the workflow again on its page below
"Actions", or with:

```bash
gh workflow enable update-postgresql.yml
```
