package main

import (
	"maps"
	"slices"
	"strings"
	"testing"
)

// proposed returns a world with an open pull request for PostgreSQL 19.1.
func proposed(t *testing.T) *world {
	t.Helper()
	w := newWorld(t)
	w.publish(19, 1, "2027-02-11")
	w.succeeds()
	w.expectPull("fix: update PostgreSQL to 19.1")
	w.expectBranch(w.pin(19, 1), w.pin(20, 0))
	return w
}

// expectPull checks that exactly one pull request is open, and its title.
func (w *world) expectPull(title string) {
	w.t.Helper()
	var open []string
	for _, p := range w.gitHub().Pulls {
		if p.State == "open" {
			open = append(open, p.Title)
		}
	}
	if len(open) != 1 || open[0] != title {
		w.t.Fatalf("open pull requests = %q, want %q", open, title)
	}
}

func (w *world) expectBranch(versions ...pin) {
	w.t.Helper()
	want := map[int]pin{}
	for _, p := range versions {
		want[p.major] = p
	}
	if got := w.branchPins().postgres; !maps.Equal(got, want) {
		w.t.Fatalf("the branch pins %v, want %v", got, want)
	}
}

// expectClosed checks that the first pull request was closed with a comment.
func (w *world) expectClosed(reason string) {
	w.t.Helper()
	p := w.gitHub().Pulls[0]
	if p.State != "closed" || len(p.Comments) != 1 ||
		!strings.Contains(p.Comments[0], reason) {
		w.t.Fatalf("pull request = %+v, want it closed because %q", p, reason)
	}
	if branch := w.branch(); branch != "" {
		w.t.Fatalf("the branch still exists at %s", branch)
	}
}

func TestNothingNew(t *testing.T) {
	w := newWorld(t)
	w.unchanged(w.succeeds)
}

func TestNewMinor(t *testing.T) {
	w := proposed(t)
	if count := w.git("rev-list", "--count",
		"main..origin/"+branchName); count != "1" {
		t.Errorf("the branch has %s commits", count)
	}
	message := w.git("log", "-1", "--format=%B", "origin/"+branchName)
	if want := "fix: update PostgreSQL to 19.1"; message != want {
		t.Errorf("commit = %q, want %q", message, want)
	}
	body := w.gitHub().Pulls[0].Body
	for _, want := range []string{
		"PostgreSQL 19.1 replaces 19.0",
		"https://www.postgresql.org/docs/release/19.1/",
		"Merging this publishes the release",
	} {
		if !strings.Contains(body, want) {
			t.Errorf("the text has no %q:\n%s", want, body)
		}
	}
	w.unchanged(w.succeeds)
}

func TestNewMinorAfterSecondBuild(t *testing.T) {
	w := newWorld(t)
	second := w.pin(19, 0)
	second.build = 2
	w.changeMain(second)
	w.unchanged(w.succeeds)
	w.publish(19, 1, "2027-02-11")
	w.succeeds()
	w.expectBranch(w.pin(19, 1), w.pin(20, 0))
}

func TestAllMajorsTogether(t *testing.T) {
	w := newWorld(t)
	w.publish(19, 1, "2027-02-11")
	w.publish(20, 1, "2027-02-11")
	w.succeeds()
	w.expectPull("fix: update PostgreSQL to 19.1 and 20.1")
	w.expectBranch(w.pin(19, 1), w.pin(20, 1))
}

func TestReadyAfterThreeFullDays(t *testing.T) {
	for _, tc := range []struct {
		name, now, modified string
		ready               bool
	}{
		{"last second", "2027-02-14T23:59:59Z", "2027-02-08T20:00:00Z", false},
		{"three days", "2027-02-15T00:00:00Z", "2027-02-08T20:00:00Z", true},
		{"replaced", "2027-02-15T19:59:59Z", "2027-02-12T20:00:00Z", false},
		{"replaced, later", "2027-02-15T20:00:00Z", "2027-02-12T20:00:00Z", true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			w := newWorld(t)
			w.publish(19, 1, "2027-02-11")
			w.replaceSource(pin{major: 19, minor: 1}, "source", tc.modified)
			w.now = at(tc.now)
			w.succeeds()
			if ready := len(w.gitHub().Pulls) == 1; ready != tc.ready {
				t.Fatalf("ready = %v, want %v", ready, tc.ready)
			}
		})
	}
}

func TestRepairsTitleAndText(t *testing.T) {
	w := proposed(t)
	want := w.gitHub().Pulls[0].Body
	branch := w.branch()
	w.changeGitHub(func(state *gitHub) {
		state.Pulls[0].Title = "another title"
		state.Pulls[0].Body = "another text"
	})
	w.succeeds()
	w.expectPull("fix: update PostgreSQL to 19.1")
	if got := w.gitHub().Pulls[0].Body; got != want {
		t.Errorf("text = %q, want %q", got, want)
	}
	if w.branch() != branch {
		t.Error("the branch changed")
	}
}

func TestNewerVersionReplacesBranch(t *testing.T) {
	w := proposed(t)
	w.publish(19, 2, "2027-05-13")
	w.now = at("2027-05-17T00:00:00Z")
	w.succeeds()
	w.expectPull("fix: update PostgreSQL to 19.2")
	w.expectBranch(w.pin(19, 2), w.pin(20, 0))
}

func TestSecondMajorJoinsLater(t *testing.T) {
	w := proposed(t)
	w.publish(20, 1, "2027-02-25")
	w.now = at("2027-03-01T00:00:00Z")
	w.succeeds()
	w.expectPull("fix: update PostgreSQL to 19.1 and 20.1")
	w.expectBranch(w.pin(19, 1), w.pin(20, 1))
}

func TestMovedMainDoesNotChangeBranch(t *testing.T) {
	w := proposed(t)
	w.changeMain()
	w.unchanged(w.succeeds)
}

func TestNewMajorOnMainDoesNotChangeBranch(t *testing.T) {
	w := proposed(t)
	w.publish(21, 0, "2027-02-11")
	w.changeMain(w.pin(21, 0))
	w.unchanged(w.succeeds)
}

func TestConflictWithMainReplacesBranch(t *testing.T) {
	w := proposed(t)
	second := w.pin(19, 0)
	second.build = 2
	w.changeMain(second)
	w.succeeds()
	w.expectPull("fix: update PostgreSQL to 19.1")
	w.expectBranch(w.pin(19, 1), w.pin(20, 0))
	if base := w.git("merge-base", "main", "origin/"+branchName); base !=
		w.git("rev-parse", "main") {
		t.Error("the branch does not start at main")
	}
}

func TestWithdrawnVersion(t *testing.T) {
	w := proposed(t)
	p := pin{major: 19, minor: 1}
	delete(w.files, sourcePath(p))
	delete(w.files, sourcePath(p)+".sha256")
	w.setLatest(19, 0, "2026-11-19")
	w.succeeds()
	w.expectClosed("PostgreSQL 19.1 is not published any more. " +
		"The latest version is 19.0.")
	w.unchanged(w.succeeds)
}

func TestSupersededByYoungVersion(t *testing.T) {
	w := proposed(t)
	w.publish(19, 2, "2027-02-25")
	w.now = at("2027-02-26T00:00:00Z")
	w.succeeds()
	w.expectClosed("PostgreSQL 19.2 replaces 19.1, and it waits until " +
		"2027-03-01 00:00 UTC.")
}

func TestSourcePublishedAgain(t *testing.T) {
	w := proposed(t)
	w.replaceSource(w.pin(19, 1), "source of 19.1", "2027-02-20T10:00:00Z")
	w.now = at("2027-02-21T00:00:00Z")
	w.succeeds()
	w.expectClosed("The source of PostgreSQL 19.1 was published again, " +
		"and it waits until 2027-02-23 10:00 UTC.")
}

func TestMainAlreadyUpdated(t *testing.T) {
	w := proposed(t)
	w.changeMain(w.pin(19, 1))
	w.succeeds()
	w.expectClosed("`main` already has these versions.")
}

func TestLeftoverBranchIsDeleted(t *testing.T) {
	w := proposed(t)
	w.changeMain(w.pin(19, 1))
	w.changeGitHub(func(state *gitHub) { state.Pulls = nil })
	w.succeeds()
	if branch := w.branch(); branch != "" {
		t.Errorf("the branch still exists at %s", branch)
	}
}

func TestContinuesAfterFailure(t *testing.T) {
	w := newWorld(t)
	w.publish(19, 1, "2027-02-11")
	w.changeGitHub(func(state *gitHub) {
		state.Fail = "POST repos/{owner}/{repo}/pulls"
	})
	w.failsWith("simulated failure")
	branch := w.branch()
	if branch == "" {
		t.Fatal("the first run did not push the branch")
	}
	w.changeGitHub(func(state *gitHub) { state.Fail = "" })
	w.succeeds()
	w.expectPull("fix: update PostgreSQL to 19.1")
	if w.branch() != branch {
		t.Error("the second run did not use the branch of the first one")
	}
}

func TestContinuesAfterFailedClosing(t *testing.T) {
	w := proposed(t)
	w.setLatest(19, 0, "2026-11-19")
	w.changeGitHub(func(state *gitHub) { state.Fail = "POST" })
	w.failsWith("simulated failure")
	if w.branch() == "" {
		t.Fatal("the branch was deleted before the comment")
	}
	w.changeGitHub(func(state *gitHub) { state.Fail = "" })
	w.succeeds()
	w.expectClosed("not published any more")
}

func TestCommitIsNotRight(t *testing.T) {
	for name, tc := range map[string]struct {
		change  func(*gitHub)
		message string
	}{
		"not signed": {
			func(state *gitHub) { state.Unsigned = true },
			"has no signature that GitHub can verify",
		},
		"another author": {
			func(state *gitHub) { state.Author = "123+other[bot]" },
			"with another author",
		},
		"another version": {
			func(state *gitHub) { state.Loses = "versions/20.env" },
			"content than expected",
		},
		"another file": {
			func(state *gitHub) { state.Loses = "README.md" },
			"content than expected",
		},
	} {
		t.Run(name, func(t *testing.T) {
			w := proposed(t)
			w.publish(19, 2, "2027-05-13")
			w.now = at("2027-05-17T00:00:00Z")
			w.changeGitHub(tc.change)
			before := w.branch()
			w.failsWith(tc.message)
			if w.branch() != before {
				t.Error("the branch changed")
			}
			w.expectPull("fix: update PostgreSQL to 19.1")
		})
	}
}

func TestCommitOfPerson(t *testing.T) {
	t.Run("in place of the one of the command", func(t *testing.T) {
		w := proposed(t)
		w.git("fetch", "--quiet", "origin")
		w.git("switch", "--quiet", branchName)
		// The author is still the command.
		w.git("commit", "--quiet", "--amend", "--message", "mine")
		w.git("push", "--quiet", "--force", "origin", branchName)
		w.publish(19, 2, "2027-05-13")
		w.now = at("2027-05-17T00:00:00Z")
		w.unchanged(func() { w.failsWith("a person changed") })
	})
	t.Run("right versions", func(t *testing.T) {
		w := proposed(t)
		w.changeBranch()
		w.changeGitHub(func(state *gitHub) { state.Pulls[0].Title = "mine" })
		w.unchanged(w.succeeds)
	})
	t.Run("wrong versions", func(t *testing.T) {
		w := proposed(t)
		w.changeBranch(w.pin(19, 0))
		w.unchanged(func() { w.failsWith("a person changed") })
	})
	t.Run("nothing is ready", func(t *testing.T) {
		w := proposed(t)
		w.changeBranch()
		w.setLatest(19, 0, "2026-11-19")
		w.unchanged(func() { w.failsWith("a person changed") })
	})
	t.Run("no pull request", func(t *testing.T) {
		w := proposed(t)
		w.changeBranch()
		w.changeGitHub(func(state *gitHub) { state.Pulls = nil })
		w.unchanged(func() { w.failsWith("a person changed") })
	})
}

func TestPullOfPerson(t *testing.T) {
	w := proposed(t)
	w.changeGitHub(func(state *gitHub) {
		state.Pulls[0].User.Login = person
		state.Pulls[0].Title = "mine"
	})
	w.unchanged(w.succeeds)
	w.publish(19, 2, "2027-05-13")
	w.now = at("2027-05-17T00:00:00Z")
	w.unchanged(func() { w.failsWith("a person changed") })
}

func TestClosedPull(t *testing.T) {
	closed := func(t *testing.T, by string) *world {
		w := proposed(t)
		w.closePull(by)
		return w
	}
	t.Run("by a person", func(t *testing.T) {
		w := closed(t, "User")
		w.unchanged(w.succeeds)
		w.changeBranch()
		w.unchanged(w.succeeds)
		w.git("push", "--quiet", "origin", "--delete", branchName)
		w.changeGitHub(func(state *gitHub) { state.Pulls[0].Title = "no" })
		w.unchanged(w.succeeds)
	})
	t.Run("by a person, and one of its versions is withdrawn", func(t *testing.T) {
		w := newWorld(t)
		w.publish(19, 1, "2027-02-11")
		w.publish(20, 1, "2027-02-11")
		w.succeeds()
		w.closePull("User")
		w.setLatest(20, 0, "2026-11-19")
		w.unchanged(w.succeeds)
	})
	t.Run("by a person, and the source is replaced", func(t *testing.T) {
		w := closed(t, "User")
		w.git("push", "--quiet", "origin", "--delete", branchName)
		w.replaceSource(w.pin(19, 1), "changed", "2027-02-11T14:00:00Z")
		w.succeeds()
		w.expectPull("fix: update PostgreSQL to 19.1")
		w.expectBranch(w.pin(19, 1), w.pin(20, 0))
	})
	t.Run("by a person, after a commit of a person", func(t *testing.T) {
		w := proposed(t)
		w.changeBranch()
		w.closePull("User")
		w.git("push", "--quiet", "origin", "--delete", branchName)
		w.succeeds()
		w.expectPull("fix: update PostgreSQL to 19.1")
	})
	t.Run("by a person, and a newer version", func(t *testing.T) {
		w := closed(t, "User")
		w.publish(19, 2, "2027-05-13")
		w.now = at("2027-05-17T00:00:00Z")
		w.succeeds()
		w.expectPull("fix: update PostgreSQL to 19.2")
	})
	t.Run("by this command", func(t *testing.T) {
		w := closed(t, "Bot")
		w.succeeds()
		w.expectPull("fix: update PostgreSQL to 19.1")
	})
	t.Run("merged and reverted", func(t *testing.T) {
		w := closed(t, "User")
		w.changeGitHub(func(state *gitHub) {
			state.Pulls[0].MergedAt = new(string)
		})
		w.succeeds()
		w.expectPull("fix: update PostgreSQL to 19.1")
	})
}

// second is the next build of a version.
func second(p pin) pin {
	p.build = 2
	return p
}

func (w *world) expectLibraries(openssl, zstd string) {
	w.t.Helper()
	want := []library{w.library(openSSL, openssl), w.library("zstd", zstd)}
	if got := w.branchPins().libraries; !slices.Equal(got, want) {
		w.t.Fatalf("the branch pins %v, want %v", got, want)
	}
}

func TestNewLibrary(t *testing.T) {
	proposed := func(t *testing.T) *world {
		w := newWorld(t)
		w.release(openSSL, "openssl-3.5.10", "2027-02-11T12:00:00Z")
		w.now = at("2027-02-14T12:00:00Z")
		w.succeeds()
		w.expectPull("fix: update OpenSSL to 3.5.10")
		w.expectBranch(second(w.pin(19, 0)), second(w.pin(20, 0)))
		w.expectLibraries("openssl-3.5.10", "v1.6.0")
		w.unchanged(w.succeeds)
		return w
	}
	t.Run("gives new builds", func(t *testing.T) { proposed(t) })
	t.Run("waits", func(t *testing.T) {
		w := newWorld(t)
		w.release(openSSL, "openssl-3.5.2", "2027-02-11T12:00:00Z")
		w.now = at("2027-02-14T11:59:59Z")
		w.unchanged(w.succeeds)
	})
	t.Run("with a new PostgreSQL", func(t *testing.T) {
		w := newWorld(t)
		w.publish(19, 1, "2027-02-11")
		w.release(openSSL, "openssl-3.5.2", "2027-02-10T12:00:00Z")
		w.release("zstd", "v1.6.1", "2027-02-10T12:00:00Z")
		w.succeeds()
		w.expectPull(
			"fix: update PostgreSQL to 19.1, OpenSSL to 3.5.2, zstd to 1.6.1")
		w.expectBranch(w.pin(19, 1), second(w.pin(20, 0)))
		w.expectLibraries("openssl-3.5.2", "v1.6.1")
	})
	t.Run("ignores other branches and previews", func(t *testing.T) {
		w := newWorld(t)
		w.release(openSSL, "openssl-3.6.0", "2027-01-01T12:00:00Z")
		w.release(openSSL, "openssl-3.5.2-beta1", "2027-01-01T12:00:00Z")
		w.release("zstd", "v1.7.0", "2027-01-01T12:00:00Z")
		w.changeGitHub(func(state *gitHub) {
			state.Releases["example/zstd"][1].Prerelease = true
		})
		w.unchanged(w.succeeds)
	})
	t.Run("is withdrawn", func(t *testing.T) {
		w := proposed(t)
		w.changeGitHub(func(state *gitHub) {
			state.Releases["example/openssl"] = state.Releases["example/openssl"][:1]
		})
		w.succeeds()
		w.expectClosed("OpenSSL 3.5.10 is not published any more")
	})
	t.Run("is superseded by a young version", func(t *testing.T) {
		w := proposed(t)
		w.release(openSSL, "openssl-3.5.11", "2027-02-14T00:00:00Z")
		w.succeeds()
		w.expectClosed("OpenSSL 3.5.11 replaces 3.5.10, and it waits until")
	})
	t.Run("is declined", func(t *testing.T) {
		w := proposed(t)
		w.closePull("User")
		w.unchanged(w.succeeds)
		w.release("zstd", "v1.6.1", "2027-02-10T12:00:00Z")
		w.succeeds()
		w.expectPull("fix: update OpenSSL to 3.5.10, zstd to 1.6.1")
	})
	t.Run("has another file", func(t *testing.T) {
		w := proposed(t)
		replace := func(index int, digest string) {
			w.changeGitHub(func(state *gitHub) {
				release := &state.Releases["example/openssl"][index]
				release.Assets[1].Digest = digest
			})
		}
		replace(1, "sha256:"+sum("changed"))
		w.unchanged(func() {
			w.failsWith("the branch update-postgresql pins OpenSSL 3.5.10 with")
		})
		replace(0, "sha256:"+sum("changed"))
		w.unchanged(func() { w.failsWith("main pins OpenSSL 3.5.1 with") })
	})
	t.Run("has a file that changed later", func(t *testing.T) {
		w := newWorld(t)
		w.release("zstd", "v1.6.1", "2027-02-01T12:00:00Z")
		w.changeGitHub(func(state *gitHub) {
			state.Releases["example/zstd"][1].Assets[1].Updated = "2027-02-11T12:00:00Z"
		})
		w.now = at("2027-02-14T11:59:59Z")
		w.unchanged(w.succeeds)
		w.now = at("2027-02-14T12:00:00Z")
		w.succeeds()
		w.expectPull("fix: update zstd to 1.6.1")
		body := w.gitHub().Pulls[0].Body
		if !strings.Contains(body, "It was released on 2027-02-01:") {
			t.Errorf("the text has another date: %s", body)
		}
	})
	// An older version that is complete is no replacement.
	for name, change := range map[string]func(*fakeRelease){
		"has no checksum": func(r *fakeRelease) { r.Assets[1].Digest = "" },
		"has no file":     func(r *fakeRelease) { r.Assets = r.Assets[:1] },
	} {
		t.Run(name, func(t *testing.T) {
			w := newWorld(t)
			w.release("zstd", "v1.6.1", "2027-01-01T12:00:00Z")
			w.release("zstd", "v1.6.2", "2027-02-11T12:00:00Z")
			w.changeGitHub(func(state *gitHub) {
				change(&state.Releases["example/zstd"][2])
			})
			w.now = at("2027-02-14T11:59:59Z")
			w.unchanged(w.succeeds)
			w.now = at("2027-02-14T12:00:00Z")
			w.unchanged(func() { w.failsWith("zstd 1.6.2 has no source file") })

			// Other updates do not wait for it.
			w.publish(19, 1, "2027-02-10")
			w.release(openSSL, "openssl-3.5.2", "2027-02-10T12:00:00Z")
			w.failsWith("zstd 1.6.2 has no source file")
			w.expectPull("fix: update PostgreSQL to 19.1, OpenSSL to 3.5.2")
			w.expectBranch(w.pin(19, 1), second(w.pin(20, 0)))
			w.expectLibraries("openssl-3.5.2", "v1.6.0")
		})
	}
	loseFile := func(w *world, index int) {
		w.changeGitHub(func(state *gitHub) {
			release := &state.Releases["example/openssl"][index]
			release.Assets = release.Assets[:1]
		})
	}
	t.Run("is superseded by a version without a file", func(t *testing.T) {
		w := proposed(t)
		w.release(openSSL, "openssl-3.5.11", "2027-02-11T12:00:00Z")
		loseFile(w, 2)
		w.failsWith("OpenSSL 3.5.11 has no source file")
		w.expectClosed("OpenSSL 3.5.11 has no source file with a checksum")
	})
	t.Run("loses its file", func(t *testing.T) {
		w := proposed(t)
		loseFile(w, 1)
		w.release("zstd", "v1.6.1", "2027-02-10T12:00:00Z")
		w.failsWith("OpenSSL 3.5.10 has no source file")
		w.expectPull("fix: update zstd to 1.6.1")
		w.expectLibraries("openssl-3.5.1", "v1.6.1")
	})
	t.Run("pinned version is missing", func(t *testing.T) {
		w := newWorld(t)
		w.changeGitHub(func(state *gitHub) { state.Releases = nil })
		w.unchanged(func() { w.failsWith("has no such release") })
	})
}

func TestMoreThanOnePull(t *testing.T) {
	w := proposed(t)
	w.changeGitHub(func(state *gitHub) {
		state.Pulls = append(state.Pulls, newPull(2, bot, "second", ""))
	})
	w.unchanged(func() { w.failsWith("has 2 open pull requests") })
}

func TestPersonPushesDuringRun(t *testing.T) {
	t.Run("before the push", func(t *testing.T) {
		w := proposed(t)
		w.publish(19, 2, "2027-05-13")
		w.now = at("2027-05-17T00:00:00Z")
		var theirs string
		w.before["push "] = func() {
			w.changeBranch()
			theirs = w.branch()
		}
		w.failsWith("stale info")
		if w.branch() != theirs {
			t.Error("the commit of the person is gone")
		}
		w.expectPull("fix: update PostgreSQL to 19.1")
	})
	t.Run("before the change of the text", func(t *testing.T) {
		w := proposed(t)
		w.changeGitHub(func(state *gitHub) { state.Pulls[0].Title = "old" })
		w.before["change the text"] = func() { w.changeBranch() }
		w.failsWith("changed during this run")
		w.expectPull("old")
	})
	t.Run("before the closing", func(t *testing.T) {
		w := proposed(t)
		w.setLatest(19, 0, "2026-11-19")
		w.before["close "] = func() { w.changeBranch() }
		w.failsWith("changed during this run")
		w.expectPull("fix: update PostgreSQL to 19.1")
	})
	t.Run("before the deletion", func(t *testing.T) {
		w := proposed(t)
		w.setLatest(19, 0, "2026-11-19")
		w.before["delete "] = func() { w.changeBranch() }
		w.failsWith("stale info")
		if w.branch() == "" {
			t.Error("the commit of the person is gone")
		}
	})
}

func TestDifferentChecksums(t *testing.T) {
	t.Run("main", func(t *testing.T) {
		w := newWorld(t)
		w.replaceSource(w.pin(19, 0), "changed", "2026-11-19T14:00:00Z")
		w.publish(19, 1, "2027-02-11")
		w.unchanged(func() { w.failsWith("main pins PostgreSQL 19.0 with") })
	})
	t.Run("branch", func(t *testing.T) {
		w := proposed(t)
		w.replaceSource(w.pin(19, 1), "changed", "2027-02-11T14:00:00Z")
		w.unchanged(func() {
			w.failsWith("the branch update-postgresql pins PostgreSQL 19.1 with")
		})
	})
	t.Run("superseded version on the branch", func(t *testing.T) {
		w := proposed(t)
		w.replaceSource(w.pin(19, 1), "changed", "2027-02-11T14:00:00Z")
		w.publish(19, 2, "2027-05-13")
		w.now = at("2027-05-17T00:00:00Z")
		w.unchanged(func() {
			w.failsWith("the branch update-postgresql pins PostgreSQL 19.1 with")
		})
	})
}

func TestMainIsNewerThanPublished(t *testing.T) {
	w := newWorld(t)
	w.publish(19, 1, "2027-02-11")
	w.changeMain(w.pin(19, 1))
	w.setLatest(19, 0, "2026-11-19")
	w.unchanged(func() { w.failsWith("main pins PostgreSQL 19.1, but") })
}

func TestUnexpectedAnswers(t *testing.T) {
	source := sourcePath(pin{major: 19, minor: 1})
	for _, tc := range []struct {
		name, path, content, message string
	}{
		{"no versions", "/versions.json", "", "read "},
		{"empty list", "/versions.json", "[]", "does not list PostgreSQL 19"},
		{
			"unknown minor", "/versions.json",
			`[{"major":"19","latestMinor":"1rc1","relDate":"2027-02-11"}]`,
			"unexpected entry",
		},
		{
			"unknown major", "/versions.json",
			`[{"major":"19beta","latestMinor":"1","relDate":"2027-02-11"}]`,
			"unexpected entry",
		},
		{
			"no date", "/versions.json",
			`[{"major":"19","latestMinor":"1"}]`, "unexpected entry",
		},
		{
			"date in the future", "/versions.json",
			`[{"major":"19","latestMinor":"1","relDate":"2027-02-16"}]`,
			"release in the future",
		},
		{
			"major twice", "/versions.json",
			`[{"major":"19","latestMinor":"1","relDate":"2027-02-11"},` +
				`{"major":"19","latestMinor":"2","relDate":"2027-02-11"}]`,
			"unexpected entry",
		},
		{"other source", source, "changed", "but the published one is"},
		{"broken checksum", source + ".sha256", "?", "is not the checksum of"},
		{
			"checksum of another file", source + ".sha256",
			sum("source of 19.1") + "  postgresql-19.0.tar.bz2\n",
			"is not the checksum of",
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			w := newWorld(t)
			w.publish(19, 1, "2027-02-11")
			w.files[tc.path] = file{tc.content, "2027-02-11T14:00:00Z"}
			w.unchanged(func() { w.failsWith(tc.message) })
		})
	}
	t.Run("missing source", func(t *testing.T) {
		w := newWorld(t)
		w.publish(19, 1, "2027-02-11")
		delete(w.files, source)
		w.unchanged(func() { w.failsWith("404 Not Found") })
	})
	t.Run("no Last-Modified", func(t *testing.T) {
		w := newWorld(t)
		w.publish(19, 1, "2027-02-11")
		w.files[source] = file{content: "source of 19.1"}
		w.unchanged(func() { w.failsWith("no valid Last-Modified") })
	})
	t.Run("version file", func(t *testing.T) {
		w := newWorld(t)
		p := w.pin(19, 0)
		p.sha256 = "?"
		w.changeMain(p)
		w.unchanged(func() { w.failsWith("unexpected content") })
	})
}

func TestNewMajorGivesOneIssue(t *testing.T) {
	w := newWorld(t)
	w.publish(18, 7, "2026-11-12")
	w.unchanged(w.succeeds)
	w.publish(21, 0, "2027-02-14")
	w.succeeds()
	issues := w.gitHub().Issues
	if len(issues) != 1 || issues[0].Title != "PostgreSQL 21 is available" {
		t.Fatalf("issues = %+v", issues)
	}
	// The list has open and closed issues, so a closed one stays closed.
	w.unchanged(w.succeeds)
	w.changeGitHub(func(state *gitHub) { state.Issues[0].Title = "Build 21" })
	w.unchanged(w.succeeds)
}

func TestDryRun(t *testing.T) {
	w := newWorld(t)
	w.apply = false
	w.publish(19, 1, "2027-02-11")
	w.publish(21, 0, "2027-02-11")
	w.unchanged(w.succeeds)
	w.bot = ""
	w.unchanged(w.succeeds)
	w.apply, w.bot = true, bot
	w.succeeds()
	w.apply = false
	w.setLatest(19, 0, "2026-11-19")
	w.unchanged(w.succeeds)
}
