package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"net/url"
	"os"
	"os/exec"
	"regexp"
	"slices"
	"strconv"
	"strings"
)

const (
	branchName = "update-postgresql"
	branchRef  = "refs/heads/" + branchName
	mainRef    = "refs/heads/main"
)

// pin is the content of a version file.
type pin struct {
	major, minor, build int
	sha256              string
}

// pins is everything that a commit pins.
type pins struct {
	// postgres has the version files by major version.
	postgres map[int]pin
	// libraries has the lines of librariesFile.
	libraries []library
}

func (p pins) clone() pins {
	return pins{maps.Clone(p.postgres), slices.Clone(p.libraries)}
}

func (p pins) equal(other pins) bool {
	return maps.Equal(p.postgres, other.postgres) &&
		slices.Equal(p.libraries, other.libraries)
}

// files returns the content of all files by name.
func (p pins) files() map[string]string {
	files := map[string]string{}
	for _, version := range p.postgres {
		files[version.file()] = version.content()
	}
	files[librariesFile] = librariesContent(p.libraries)
	return files
}

func (p pin) version() string { return fmt.Sprintf("%d.%d", p.major, p.minor) }

func (p pin) file() string { return fmt.Sprintf("versions/%d.env", p.major) }

func (p pin) content() string {
	return fmt.Sprintf("VERSION=%s\nBUILD=%d\nSHA256=%s\n",
		p.version(), p.build, p.sha256)
}

var pinFormat = regexp.MustCompile(`^VERSION=([0-9]+)\.([0-9]+)
BUILD=([0-9]+)
SHA256=([0-9a-f]{64})
$`)

func parsePin(name, content string) (pin, error) {
	var p pin
	match := pinFormat.FindStringSubmatch(content)
	if match != nil {
		var errs [3]error
		p.major, errs[0] = strconv.Atoi(match[1])
		p.minor, errs[1] = strconv.Atoi(match[2])
		p.build, errs[2] = strconv.Atoi(match[3])
		p.sha256 = match[4]
		if errors.Join(errs[:]...) != nil {
			match = nil
		}
	}
	if match == nil || p.file() != name || p.content() != content {
		return pin{}, fmt.Errorf("%s has unexpected content: %q", name, content)
	}
	return p, nil
}

// repository is the state on GitHub. It never changes the working tree.
type repository struct {
	dir string
	// bot is the login of the GitHub App. A dry run can do without it, and
	// then takes every commit and pull request for its own.
	bot string
	// main and branch are commits. branch is empty if it does not exist.
	main, branch string
}

func (r *repository) git(args ...string) (string, error) {
	return run(r.dir, nil, "", "git", args...)
}

func run(
	dir string, env []string, input, name string, args ...string,
) (string, error) {
	cmd := exec.Command(name, args...)
	cmd.Dir = dir
	cmd.Env = append(os.Environ(), env...)
	cmd.Stdin = strings.NewReader(input)
	var stdout, stderr bytes.Buffer
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	if err := cmd.Run(); err != nil {
		return stdout.String(), fmt.Errorf("%s %s: %w: %s", name,
			strings.Join(args, " "), err, strings.TrimSpace(stderr.String()))
	}
	return strings.TrimSpace(stdout.String()), nil
}

// heads returns the commits of main and of the update branch on GitHub.
func (r *repository) heads() (mainHead, branchHead string, err error) {
	output, err := r.git("ls-remote", "origin", mainRef, branchRef)
	if err != nil {
		return "", "", err
	}
	for line := range strings.Lines(output) {
		commit, ref, _ := strings.Cut(strings.TrimSpace(line), "\t")
		switch ref {
		case mainRef:
			mainHead = commit
		case branchRef:
			branchHead = commit
		}
	}
	if mainHead == "" {
		return "", "", errors.New("origin has no branch main")
	}
	return mainHead, branchHead, nil
}

func (r *repository) fetch() error {
	var err error
	if r.main, r.branch, err = r.heads(); err != nil {
		return err
	}
	args := []string{"fetch", "--quiet", "--no-tags", "origin", r.main}
	if r.branch != "" {
		args = append(args, r.branch)
	}
	_, err = r.git(args...)
	return err
}

// pins reads the version files and the libraries of a commit or tree.
func (r *repository) pins(tree string) (pins, error) {
	files, err := r.git("ls-tree", "--name-only", tree, "versions/")
	if err != nil {
		return pins{}, err
	}
	result := pins{postgres: map[int]pin{}}
	for name := range strings.FieldsSeq(files) {
		content, err := r.git("show", tree+":"+name)
		if err != nil {
			return pins{}, err
		}
		p, err := parsePin(name, content+"\n")
		if err != nil {
			return pins{}, fmt.Errorf("%s: %w", tree, err)
		}
		result.postgres[p.major] = p
	}
	if len(result.postgres) == 0 {
		return result, nil
	}
	content, err := r.git("show", tree+":"+librariesFile)
	if err != nil {
		return pins{}, err
	}
	if result.libraries, err = parseLibraries(content + "\n"); err != nil {
		return pins{}, fmt.Errorf("%s: %w", tree, err)
	}
	return result, nil
}

// merged reads the pins that main would have after merging the branch. They are
// empty if there is a conflict. So a branch that is only behind main stays.
func (r *repository) merged() (pins, error) {
	output, err := r.git("merge-tree", "--write-tree", r.main, r.branch)
	if err != nil {
		var exit *exec.ExitError
		if errors.As(err, &exit) && exit.ExitCode() == 1 {
			return pins{}, nil
		}
		return pins{}, err
	}
	return r.pins(output)
}

// isOurs checks that this command made every commit up to this one that main
// lacks. GitHub is the committer of what an App creates through the API.
func (r *repository) isOurs(commit string) (bool, error) {
	if r.bot == "" {
		return true, nil
	}
	emails, err := r.git("log", "--format=%ae %ce", r.main+".."+commit)
	if err != nil {
		return false, err
	}
	ours := regexp.MustCompile(`^[0-9]+\+` + regexp.QuoteMeta(r.bot) +
		`@users\.noreply\.github\.com noreply@github\.com$`)
	for line := range strings.Lines(emails) {
		if !ours.MatchString(strings.TrimSpace(line)) {
			return false, nil
		}
	}
	return true, nil
}

// push replaces the branch with one commit on main that pins the versions. It
// fails if somebody changed the branch after this run looked at it.
func (r *repository) push(wanted pins, message string) error {
	commit, err := r.createCommit(wanted.files(), message)
	if err != nil {
		return err
	}
	// Git pushes the commit, because it can refuse to replace other work.
	if _, err := r.git("fetch", "--quiet", "--no-tags", "origin",
		commit); err != nil {
		return err
	}
	created, err := r.pins(commit)
	if err != nil {
		return err
	}
	changed, err := r.git("diff", "--name-only", r.main, commit)
	if err != nil {
		return err
	}
	right := created.equal(wanted)
	for name := range strings.FieldsSeq(changed) {
		_, expected := wanted.files()[name]
		right = right && expected
	}
	ours, err := r.isOurs(commit)
	if err != nil {
		return err
	}
	if !ours || !right {
		return fmt.Errorf("GitHub created the commit %s with another author, "+
			"committer, or content than expected; %s stays as it was",
			commit, branchName)
	}
	return r.pushBranch(commit)
}

// createCommit makes a commit on main through the API, and no branch has it yet.
// GitHub signs it, because an App makes it and the request has no author.
func (r *repository) createCommit(
	files map[string]string, message string,
) (string, error) {
	base, err := r.git("rev-parse", r.main+"^{tree}")
	if err != nil {
		return "", err
	}
	type entry struct {
		Path    string `json:"path"`
		Mode    string `json:"mode"`
		Type    string `json:"type"`
		Content string `json:"content"`
	}
	var entries []entry
	for _, name := range slices.Sorted(maps.Keys(files)) {
		entries = append(entries, entry{name, "100644", "blob", files[name]})
	}
	var tree struct {
		SHA string `json:"sha"`
	}
	if err := r.gh(map[string]any{"base_tree": base, "tree": entries}, &tree,
		"--method", "POST", "repos/{owner}/{repo}/git/trees"); err != nil {
		return "", err
	}
	var commit struct {
		SHA          string `json:"sha"`
		Verification struct {
			Verified bool   `json:"verified"`
			Reason   string `json:"reason"`
		} `json:"verification"`
	}
	if err := r.gh(map[string]any{
		"message": message, "tree": tree.SHA, "parents": []string{r.main},
	}, &commit, "--method", "POST", "repos/{owner}/{repo}/git/commits"); err != nil {
		return "", err
	}
	if !commit.Verification.Verified {
		return "", fmt.Errorf("the commit %s has no signature that GitHub can "+
			"verify (%s), and rules for signed commits would block it; %s stays "+
			"as it was",
			commit.SHA, commit.Verification.Reason, branchName)
	}
	return commit.SHA, nil
}

func (r *repository) deleteBranch() error { return r.pushBranch("") }

func (r *repository) pushBranch(commit string) error {
	if _, err := r.git("push", "--quiet",
		"--force-with-lease="+branchRef+":"+r.branch,
		"origin", commit+":"+branchRef); err != nil {
		return err
	}
	r.branch = commit
	return nil
}

// checkBranch fails if the branch is not what this run saw or pushed.
func (r *repository) checkBranch() error {
	_, branch, err := r.heads()
	if err != nil {
		return err
	}
	if branch != r.branch {
		return fmt.Errorf("%s changed during this run", branchName)
	}
	return nil
}

type pull struct {
	Number int    `json:"number"`
	Title  string `json:"title"`
	Body   string `json:"body"`
	User   struct {
		Login string `json:"login"`
	} `json:"user"`
	Base struct {
		Ref string `json:"ref"`
	} `json:"base"`
}

func (r *repository) pullIsOurs(p *pull) bool {
	return (r.bot == "" || p.User.Login == r.bot) && p.Base.Ref == "main"
}

// gh sends a request to the GitHub API and decodes the answer into result.
func (r *repository) gh(request, result any, args ...string) error {
	input := ""
	if request != nil {
		encoded, err := json.Marshal(request)
		if err != nil {
			return err
		}
		input = string(encoded)
		args = append(args, "--input", "-")
	}
	output, err := run(r.dir, nil, input, "gh", append([]string{"api"}, args...)...)
	if err != nil || result == nil {
		return err
	}
	return json.Unmarshal([]byte(output), result)
}

// openPull returns the open pull request of the branch in this repository.
func (r *repository) openPull() (*pull, error) {
	var found []pull
	if err := r.gh(nil, &found, "repos/{owner}/{repo}/pulls?state=open&head="+
		"{owner}:"+branchName); err != nil {
		return nil, err
	}
	switch len(found) {
	case 0:
		return nil, nil
	case 1:
		return &found[0], nil
	}
	return nil, fmt.Errorf("%s has %d open pull requests; a person has to look",
		branchName, len(found))
}

// closedPull returns the last pull request of the branch if a person closed it
// without merging it.
func (r *repository) closedPull() (*pull, error) {
	var closed []struct {
		pull
		MergedAt *string `json:"merged_at"`
	}
	if err := r.gh(nil, &closed, "repos/{owner}/{repo}/pulls?state=closed&head="+
		"{owner}:"+branchName+"&sort=created&direction=desc&per_page=1"); err != nil {
		return nil, err
	}
	if len(closed) == 0 || closed[0].MergedAt != nil {
		return nil, nil
	}
	var closing struct {
		ClosedBy struct {
			Type string `json:"type"`
		} `json:"closed_by"`
	}
	if err := r.gh(nil, &closing, fmt.Sprintf(
		"repos/{owner}/{repo}/issues/%d", closed[0].Number)); err != nil {
		return nil, err
	}
	if closing.ClosedBy.Type != "User" {
		return nil, nil
	}
	return &closed[0].pull, nil
}

// fetchPull returns the last commit of a pull request. GitHub keeps it after
// the branch is gone.
func (r *repository) fetchPull(number int) (string, error) {
	if _, err := r.git("fetch", "--quiet", "--no-tags", "origin",
		fmt.Sprintf("refs/pull/%d/head", number)); err != nil {
		return "", err
	}
	return r.git("rev-parse", "FETCH_HEAD")
}

func (r *repository) createPull(title, body string) error {
	if err := r.checkBranch(); err != nil {
		return err
	}
	return r.gh(map[string]string{
		"title": title, "body": body, "head": branchName, "base": "main",
	}, nil, "--method", "POST", "repos/{owner}/{repo}/pulls")
}

func (r *repository) editPull(number int, title, body string) error {
	if err := r.checkBranch(); err != nil {
		return err
	}
	return r.gh(map[string]string{"title": title, "body": body}, nil,
		"--method", "PATCH", fmt.Sprintf("repos/{owner}/{repo}/pulls/%d", number))
}

func (r *repository) closePull(number int, comment string) error {
	if err := r.checkBranch(); err != nil {
		return err
	}
	if err := r.gh(map[string]string{"body": comment}, nil, "--method", "POST",
		fmt.Sprintf("repos/{owner}/{repo}/issues/%d/comments", number)); err != nil {
		return err
	}
	return r.gh(map[string]string{"state": "closed"}, nil, "--method", "PATCH",
		fmt.Sprintf("repos/{owner}/{repo}/pulls/%d", number))
}

type issue struct {
	Title string `json:"title"`
	Body  string `json:"body"`
}

// issues returns all issues, open and closed, of the bot.
func (r *repository) issues() ([]issue, error) {
	query := "state=all&per_page=100"
	if r.bot != "" {
		query += "&creator=" + url.QueryEscape(r.bot)
	}
	var pages [][]issue
	if err := r.gh(nil, &pages, "--paginate", "--slurp",
		"repos/{owner}/{repo}/issues?"+query); err != nil {
		return nil, err
	}
	return slices.Concat(pages...), nil
}

func (r *repository) createIssue(title, body string) error {
	return r.gh(map[string]string{"title": title, "body": body}, nil,
		"--method", "POST", "repos/{owner}/{repo}/issues")
}
