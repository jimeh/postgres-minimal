package main

import (
	"cmp"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

const (
	bot    = "example[bot]"
	person = "person"
)

// The test binary is also the fake gh, through a link with that name.
func TestMain(m *testing.M) {
	if filepath.Base(os.Args[0]) == "gh" {
		if err := fakeGH(os.Args[1:]); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		return
	}
	os.Exit(runTests(m))
}

func runTests(m *testing.M) int {
	bin, err := os.MkdirTemp("", "fake-gh-")
	if err != nil {
		panic(err)
	}
	defer func() { _ = os.RemoveAll(bin) }()
	executable, err := os.Executable()
	if err != nil {
		panic(err)
	}
	if err := os.Symlink(executable, filepath.Join(bin, "gh")); err != nil {
		panic(err)
	}
	// A Git hook sets some of these, and they would point the tests at this
	// repository.
	for name, value := range map[string]string{
		"PATH":              bin + string(filepath.ListSeparator) + os.Getenv("PATH"),
		"GIT_CONFIG_GLOBAL": os.DevNull,
		"GIT_DIR":           "",
		"GIT_INDEX_FILE":    "",
		"GIT_WORK_TREE":     "",
	} {
		change := func() error { return os.Setenv(name, value) }
		if value == "" {
			change = func() error { return os.Unsetenv(name) }
		}
		if err := change(); err != nil {
			panic(err)
		}
	}
	return m.Run()
}

// stateFile is next to the clone in which the command runs gh.
const stateFile = "../github.json"

// gitHub is the state of the fake gh.
type gitHub struct {
	Pulls  []fakePull
	Issues []issue
	// Releases has the releases of the libraries by repository.
	Releases map[string][]fakeRelease
	Writes   []string
	// Unsigned makes GitHub create commits without a signature.
	Unsigned bool
	// Loses is a file that new commits do not have.
	Loses string
	// Author replaces the first part of the author's email of new commits.
	Author string
	// Fail makes the request that contains it fail.
	Fail string
}

type fakeRelease struct {
	Tag        string      `json:"tag_name"`
	Prerelease bool        `json:"prerelease"`
	Published  string      `json:"published_at"`
	Assets     []fakeAsset `json:"assets"`
}

type fakeAsset struct {
	Name    string `json:"name"`
	Digest  string `json:"digest"`
	Updated string `json:"updated_at"`
}

type fakePull struct {
	pull
	State    string
	MergedAt *string `json:"merged_at"`
	// ClosedBy is the type of the account, User or Bot.
	ClosedBy string
	Comments []string
}

func fakeGH(args []string) (err error) {
	data, err := os.ReadFile(stateFile)
	if err != nil {
		return err
	}
	var state gitHub
	if err := json.Unmarshal(data, &state); err != nil {
		return err
	}
	defer func() {
		data, _ := json.Marshal(state)
		if writeErr := os.WriteFile(stateFile, data, 0o600); err == nil {
			err = writeErr
		}
	}()

	request := strings.Join(args, " ")
	if state.Fail != "" && strings.Contains(request, state.Fail) {
		return fmt.Errorf("simulated failure of %s", request)
	}
	var body []byte
	if rest, found := strings.CutSuffix(request, " --input -"); found {
		request = rest
		if body, err = io.ReadAll(os.Stdin); err != nil {
			return err
		}
	}
	request = strings.ReplaceAll(request, "repos/{owner}/{repo}/", "")
	if strings.Contains(request, "--method") {
		state.Writes = append(state.Writes, request)
	}
	switch request {
	case "api --method POST git/trees":
		return createTree(body, state.Loses)
	case "api --method POST git/commits":
		return createCommit(body, state)
	}
	input := map[string]string{}
	if body != nil {
		if err := json.Unmarshal(body, &input); err != nil {
			return err
		}
	}
	var number int
	if repository, found := strings.CutSuffix(strings.TrimPrefix(
		request, "api repos/"), "/releases?per_page=100"); found {
		return json.NewEncoder(os.Stdout).Encode(state.Releases[repository])
	}
	switch {
	case request == "api pulls?state=open&head={owner}:"+branchName:
		open := []pull{}
		for _, p := range state.Pulls {
			if p.State == "open" {
				open = append(open, p.pull)
			}
		}
		return json.NewEncoder(os.Stdout).Encode(open)
	case request == "api pulls?state=closed&head={owner}:"+branchName+
		"&sort=created&direction=desc&per_page=1":
		closed := []fakePull{}
		for _, p := range slices.Backward(state.Pulls) {
			if p.State == "closed" && len(closed) == 0 {
				closed = append(closed, p)
			}
		}
		return json.NewEncoder(os.Stdout).Encode(closed)
	case scan(request, "api issues/%d", &number):
		return json.NewEncoder(os.Stdout).Encode(map[string]any{
			"closed_by": map[string]string{"type": state.Pulls[number-1].ClosedBy},
		})
	case request == "api --paginate --slurp issues?state=all&per_page=100",
		request == "api --paginate --slurp issues?state=all&per_page=100&"+
			"creator=example%5Bbot%5D":
		// Two pages, as GitHub does with many issues.
		return json.NewEncoder(os.Stdout).Encode(
			[][]issue{{{Title: "another issue"}}, state.Issues})
	case request == "api --method POST issues":
		state.Issues = append(state.Issues,
			issue{Title: input["title"], Body: input["body"]})
	case request == "api --method POST pulls":
		if input["head"] != branchName || input["base"] != "main" {
			return fmt.Errorf("unexpected pull request: %v", input)
		}
		state.Pulls = append(state.Pulls, newPull(
			len(state.Pulls)+1, bot, input["title"], input["body"]))
	case scan(request, "api --method PATCH pulls/%d", &number):
		p := &state.Pulls[number-1]
		if input["state"] != "" {
			p.State, p.ClosedBy = input["state"], "Bot"
			return nil
		}
		p.Title, p.Body = input["title"], input["body"]
	case scan(request, "api --method POST issues/%d/comments", &number):
		p := &state.Pulls[number-1]
		p.Comments = append(p.Comments, input["body"])
	default:
		return fmt.Errorf("unexpected request: %s", request)
	}
	return nil
}

// remote is the repository on the fake GitHub, next to the clone.
const remote = "../remote"

func createTree(body []byte, loses string) error {
	var input struct {
		Base string `json:"base_tree"`
		Tree []struct{ Path, Mode, Type, Content string }
	}
	if err := json.Unmarshal(body, &input); err != nil {
		return err
	}
	directory, err := os.MkdirTemp("", "fake-index-")
	if err != nil {
		return err
	}
	defer func() { _ = os.RemoveAll(directory) }()
	env := []string{"GIT_INDEX_FILE=" + filepath.Join(directory, "index")}
	if _, err := run(remote, env, "", "git", "read-tree", input.Base); err != nil {
		return err
	}
	for _, entry := range input.Tree {
		if entry.Type != "blob" {
			return fmt.Errorf("unexpected type in a tree: %+v", entry)
		}
		blob, err := run(remote, env, entry.Content,
			"git", "hash-object", "-w", "--stdin")
		if err != nil {
			return err
		}
		if _, err := run(remote, env, "", "git", "update-index", "--add",
			"--cacheinfo", entry.Mode+","+blob+","+entry.Path); err != nil {
			return err
		}
	}
	if loses != "" {
		// Mode 0 removes a file.
		if _, err := run(remote, env, "0 "+strings.Repeat("0", 40)+"\t"+loses,
			"git", "update-index", "--index-info"); err != nil {
			return err
		}
	}
	tree, err := run(remote, env, "", "git", "write-tree")
	if err != nil {
		return err
	}
	return json.NewEncoder(os.Stdout).Encode(map[string]string{"sha": tree})
}

// createCommit signs like GitHub, which does it only without an own author.
func createCommit(body []byte, state gitHub) error {
	var input struct {
		Message, Tree                string
		Parents                      []string
		Author, Committer, Signature any
	}
	if err := json.Unmarshal(body, &input); err != nil {
		return err
	}
	if len(input.Parents) != 1 {
		return fmt.Errorf("unexpected parents: %q", input.Parents)
	}
	author := cmp.Or(state.Author, "123+"+bot) + "@users.noreply.github.com"
	commit, err := run(remote, []string{
		"GIT_AUTHOR_NAME=" + bot, "GIT_AUTHOR_EMAIL=" + author,
		"GIT_COMMITTER_NAME=GitHub", "GIT_COMMITTER_EMAIL=noreply@github.com",
	}, input.Message, "git", "commit-tree", input.Tree, "-p", input.Parents[0])
	if err != nil {
		return err
	}
	verification := map[string]any{"verified": true, "reason": "valid"}
	if state.Unsigned || input.Author != nil || input.Committer != nil ||
		input.Signature != nil {
		verification = map[string]any{"verified": false, "reason": "unsigned"}
	}
	return json.NewEncoder(os.Stdout).Encode(
		map[string]any{"sha": commit, "verification": verification})
}

func scan(request, format string, number *int) bool {
	_, err := fmt.Sscanf(request, format, number)
	return err == nil && request == fmt.Sprintf(format, *number)
}

func newPull(number int, author, title, body string) fakePull {
	p := fakePull{State: "open"}
	p.Number, p.Title, p.Body = number, title, body
	p.User.Login, p.Base.Ref = author, "main"
	return p
}

// world has a fake postgresql.org, a fake GitHub, and a real Git remote.
type world struct {
	t     *testing.T
	now   time.Time
	apply bool
	bot   string
	// files are the responses of the fake postgresql.org by path.
	files map[string]file
	// before runs before a change whose description has this prefix.
	before map[string]func()
	server *httptest.Server
	state  string
	// person and command are clones of the same remote.
	person, command string
}

type file struct{ content, modified string }

// newWorld has PostgreSQL 19.0 and 20.0 pinned and published.
func newWorld(t *testing.T) *world {
	t.Helper()
	t.Parallel()
	root := t.TempDir()
	w := &world{
		t: t, now: at("2027-02-15T00:00:00Z"), apply: true, bot: bot,
		files: map[string]file{}, before: map[string]func(){},
		person:  filepath.Join(root, "person"),
		command: filepath.Join(root, "command"),
	}
	w.server = httptest.NewServer(http.HandlerFunc(
		func(response http.ResponseWriter, request *http.Request) {
			file, ok := w.files[request.URL.Path]
			if !ok {
				http.NotFound(response, request)
				return
			}
			if file.modified != "" {
				response.Header().Set("Last-Modified",
					at(file.modified).Format(http.TimeFormat))
			}
			_, _ = io.WriteString(response, file.content)
		}))
	t.Cleanup(w.server.Close)

	w.state = filepath.Join(w.command, stateFile)
	w.setGitHub(gitHub{})

	remote := filepath.Join(root, "remote")
	w.gitIn(root, "init", "--quiet", "--bare", "--initial-branch=main", remote)
	// GitHub allows this too.
	w.gitIn(remote, "config", "uploadpack.allowAnySHA1InWant", "true")
	w.gitIn(root, "clone", "--quiet", remote, w.person)
	w.git("switch", "--quiet", "--orphan", "main")
	w.publish(19, 0, "2026-11-19")
	w.publish(20, 0, "2026-11-19")
	w.release(openSSL, "openssl-3.5.1", "2026-10-01T12:00:00Z")
	w.release("zstd", "v1.6.0", "2026-10-01T12:00:00Z")
	w.writeLibraries(w.library(openSSL, "openssl-3.5.1"), w.library("zstd", "v1.6.0"))
	w.must(os.WriteFile(filepath.Join(w.person, "README.md"), nil, 0o600))
	w.commit(person, w.pin(19, 0), w.pin(20, 0))
	w.git("push", "--quiet", "origin", "main")
	w.gitIn(root, "clone", "--quiet", remote, w.command)
	return w
}

func at(value string) time.Time {
	parsed, err := time.Parse(time.RFC3339, value)
	if err != nil {
		panic(err)
	}
	return parsed
}

func (w *world) must(err error) {
	w.t.Helper()
	if err != nil {
		w.t.Fatal(err)
	}
}

func sum(content string) string {
	return fmt.Sprintf("%x", sha256.Sum256([]byte(content)))
}

func sourcePath(p pin) string {
	return "/source/v" + p.version() + "/" + fileName(p)
}

// publish makes a version the latest one of its major version.
func (w *world) publish(major, minor int, date string) {
	p := pin{major: major, minor: minor}
	w.replaceSource(p, "source of "+p.version(), date+"T14:00:00Z")
	w.setLatest(major, minor, date)
}

func (w *world) replaceSource(p pin, content, modified string) {
	w.files[sourcePath(p)] = file{content, modified}
	w.files[sourcePath(p)+".sha256"] = file{
		content: sum(content) + "  " + fileName(p) + "\n",
	}
}

func (w *world) setLatest(major, minor int, date string) {
	const name = "/versions.json"
	entries := []map[string]any{}
	if old := w.files[name].content; old != "" {
		w.must(json.Unmarshal([]byte(old), &entries))
	} else {
		entries = append(entries, map[string]any{
			"major": "9.6", "latestMinor": "24", "relDate": "2021-11-11",
		})
	}
	entries = slices.DeleteFunc(entries, func(entry map[string]any) bool {
		return entry["major"] == fmt.Sprint(major)
	})
	entries = append(entries, map[string]any{
		"major": fmt.Sprint(major), "latestMinor": fmt.Sprint(minor),
		"relDate": date, "supported": true,
	})
	data, err := json.Marshal(entries)
	w.must(err)
	w.files[name] = file{content: string(data)}
}

// pin returns what a version file has for a published version.
func (w *world) pin(major, minor int) pin {
	p := pin{major: major, minor: minor, build: 1}
	p.sha256 = sum(w.files[sourcePath(p)].content)
	return p
}

// release publishes a version of a library, whose repository is example/<name>.
func (w *world) release(name, tag, date string) {
	w.t.Helper()
	l := w.library(name, tag)
	w.changeGitHub(func(state *gitHub) {
		if state.Releases == nil {
			state.Releases = map[string][]fakeRelease{}
		}
		state.Releases[l.repository] = append(state.Releases[l.repository],
			fakeRelease{Tag: tag, Published: date, Assets: []fakeAsset{
				{Name: name + ".zip", Digest: "sha256:0", Updated: date},
				{
					Name:   name + "-" + l.version() + ".tar.gz",
					Digest: "sha256:" + l.sha256, Updated: date,
				},
			}})
	})
}

func (w *world) library(name, tag string) library {
	return library{name, "example/" + name, tag, sum(tag)}
}

func (w *world) writeLibraries(libraries ...library) {
	w.t.Helper()
	file := filepath.Join(w.person, librariesFile)
	w.must(os.MkdirAll(filepath.Dir(file), 0o700))
	w.must(os.WriteFile(file, []byte(librariesContent(libraries)), 0o600))
}

func (w *world) gitIn(dir string, args ...string) string {
	w.t.Helper()
	output, err := run(dir, []string{
		"GIT_AUTHOR_NAME=" + person, "GIT_AUTHOR_EMAIL=person@example.com",
		"GIT_COMMITTER_NAME=" + person, "GIT_COMMITTER_EMAIL=person@example.com",
	}, "", "git", args...)
	w.must(err)
	return output
}

func (w *world) git(args ...string) string {
	w.t.Helper()
	return w.gitIn(w.person, args...)
}

// commit pins versions in a new commit of the person's clone.
func (w *world) commit(message string, versions ...pin) {
	w.t.Helper()
	for _, p := range versions {
		name := filepath.Join(w.person, p.file())
		w.must(os.MkdirAll(filepath.Dir(name), 0o700))
		w.must(os.WriteFile(name, []byte(p.content()), 0o600))
	}
	w.git("add", "--all")
	w.git("commit", "--quiet", "--allow-empty", "--message", message)
}

// changeMain lets a person commit to main.
func (w *world) changeMain(versions ...pin) {
	w.t.Helper()
	w.git("switch", "--quiet", "main")
	w.commit("change main", versions...)
	w.git("push", "--quiet", "origin", "main")
}

// changeBranch lets a person commit to the update branch.
func (w *world) changeBranch(versions ...pin) {
	w.t.Helper()
	w.git("fetch", "--quiet", "origin")
	w.git("switch", "--quiet", "--force-create", branchName,
		"origin/"+branchName)
	w.commit("change the branch", versions...)
	w.git("push", "--quiet", "origin", branchName)
}

func (w *world) gitHub() gitHub {
	w.t.Helper()
	var state gitHub
	data, err := os.ReadFile(w.state)
	w.must(err)
	w.must(json.Unmarshal(data, &state))
	return state
}

func (w *world) setGitHub(state gitHub) {
	w.t.Helper()
	data, err := json.Marshal(state)
	w.must(err)
	w.must(os.WriteFile(w.state, data, 0o600))
}

// changeGitHub changes the state of GitHub, and forgets the earlier writes.
func (w *world) changeGitHub(change func(*gitHub)) {
	w.t.Helper()
	state := w.gitHub()
	state.Writes = nil
	change(&state)
	w.setGitHub(state)
}

// closePull closes the first pull request without a merge. As on GitHub, its
// last commit stays available.
func (w *world) closePull(by string) {
	w.t.Helper()
	w.git("fetch", "--quiet", "origin")
	w.git("push", "--quiet", "origin",
		"origin/"+branchName+":refs/pull/1/head")
	w.changeGitHub(func(state *gitHub) {
		state.Pulls[0].State, state.Pulls[0].ClosedBy = "closed", by
	})
}

// branch returns the commit of the update branch, or nothing.
func (w *world) branch() string {
	w.t.Helper()
	commit, _, _ := strings.Cut(w.git("ls-remote", "origin", branchRef), "\t")
	return commit
}

// branchPins returns the version files of the update branch.
func (w *world) branchPins() pins {
	w.t.Helper()
	w.git("fetch", "--quiet", "origin")
	r := repository{dir: w.person}
	versions, err := r.pins("origin/" + branchName)
	w.must(err)
	return versions
}

// Write lets the world act between the announcement of a change and the change.
func (w *world) Write(line []byte) (int, error) {
	for prefix, action := range w.before {
		if strings.HasPrefix(string(line), prefix) {
			action()
		}
	}
	return w.t.Output().Write(line)
}

func (w *world) run() error {
	u := updater{
		repository: repository{dir: w.command, bot: w.bot},
		site: site{
			client:    w.server.Client(),
			versions:  w.server.URL + "/versions.json",
			downloads: w.server.URL + "/source",
		},
		now: w.now, minAge: 3 * day, apply: w.apply, out: w,
	}
	return u.run()
}

func (w *world) succeeds() {
	w.t.Helper()
	w.must(w.run())
}

func (w *world) failsWith(message string) {
	w.t.Helper()
	err := w.run()
	if err == nil || !strings.Contains(err.Error(), message) {
		w.t.Fatalf("error = %v, want %q", err, message)
	}
}

// unchanged runs an action, and checks that the branch and GitHub stay.
func (w *world) unchanged(action func()) {
	w.t.Helper()
	w.changeGitHub(func(*gitHub) {})
	before := w.branch()
	action()
	if after := w.branch(); after != before {
		w.t.Errorf("the branch changed from %q to %q", before, after)
	}
	if writes := w.gitHub().Writes; len(writes) > 0 {
		w.t.Errorf("unexpected writes to GitHub: %q", writes)
	}
}
