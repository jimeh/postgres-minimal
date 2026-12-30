// Command update-postgresql opens a pull request when PostgreSQL has published
// a new minor version, and an issue when it has published a new major version.
// docs/updates.md describes the rules.
package main

import (
	"errors"
	"flag"
	"fmt"
	"io"
	"maps"
	"net/http"
	"os"
	"slices"
	"strings"
	"time"
)

const day = 24 * time.Hour

type updater struct {
	repository
	site
	now     time.Time
	minAge  time.Duration
	apply   bool
	updates []update
	out     io.Writer
}

// update is a pinned version, and the version that replaces it.
type update struct {
	from, to pin
	released time.Time
}

func main() {
	u := updater{
		repository: repository{dir: "."},
		site: site{
			client:    &http.Client{Timeout: 5 * time.Minute},
			versions:  "https://www.postgresql.org/versions.json",
			downloads: "https://ftp.postgresql.org/pub/source",
		},
		now: time.Now().UTC(),
		out: os.Stdout,
	}
	minAgeDays := flag.Int("min-age-days", 3,
		"full days between a release and its pull request")
	flag.BoolVar(&u.apply, "apply", false,
		"change the repository on GitHub instead of printing what would change")
	flag.StringVar(&u.bot, "bot", "",
		"login of the GitHub App that runs this, such as example[bot]")
	flag.Parse()
	u.minAge = time.Duration(*minAgeDays) * day
	if flag.NArg() > 0 || *minAgeDays < 0 || (u.apply && u.bot == "") {
		fmt.Fprintln(os.Stderr, "-apply needs -bot, days cannot be negative, "+
			"and there are no arguments")
		os.Exit(2)
	}
	if err := u.run(); err != nil {
		fmt.Fprintln(os.Stderr, "update PostgreSQL:", err)
		os.Exit(1)
	}
}

// run reads and checks the whole state first, and only then changes something.
func (u *updater) run() error {
	if err := u.fetch(); err != nil {
		return err
	}
	pinned, err := u.pins(u.main)
	if err != nil {
		return err
	}
	if len(pinned) == 0 {
		return errors.New("main has no version files")
	}
	published, err := u.published(u.now)
	if err != nil {
		return err
	}
	wanted, waiting, err := u.findUpdates(pinned, published)
	if err != nil {
		return err
	}
	proposal, err := u.readProposal(pinned, wanted, published)
	if err != nil {
		return err
	}
	declined := false
	if proposal.pull == nil && len(u.updates) > 0 {
		if declined, err = u.declined(); err != nil {
			return err
		}
	}
	majors, err := u.newMajors(pinned, published)
	if err != nil {
		return err
	}

	for _, major := range majors {
		if err := u.announce(major); err != nil {
			return err
		}
	}
	switch {
	case declined:
		u.printf("a person closed the pull request for these versions; " +
			"open it again to continue with it")
		return nil
	case proposal.foreign:
		return u.leaveToPerson(proposal)
	case len(u.updates) > 0:
		return u.propose(proposal, wanted)
	default:
		return u.withdraw(proposal,
			closingReasons(proposal.pins, pinned, published, waiting))
	}
}

// findUpdates returns the versions that main should pin, and until when a
// version that is newer, but not ready, has to wait.
func (u *updater) findUpdates(
	pinned pins, published map[int]release,
) (wanted pins, waiting map[int]time.Time, err error) {
	wanted, waiting = maps.Clone(pinned), map[int]time.Time{}
	for _, major := range slices.Sorted(maps.Keys(pinned)) {
		current := pinned[major]
		latest, ok := published[major]
		if !ok {
			return nil, nil, fmt.Errorf(
				"postgresql.org does not list PostgreSQL %d", major)
		}
		if current.minor > latest.minor {
			return nil, nil, fmt.Errorf("main pins PostgreSQL %s, but the "+
				"published version is %s; a person has to look",
				current.version(), latest.version())
		}
		if err := u.checkPin("main", current); err != nil {
			return nil, nil, err
		}
		if current.minor == latest.minor {
			u.printf("PostgreSQL %s is the latest version of %d",
				current.version(), major)
			continue
		}

		// The announcement can be at any time of its day, in any time zone.
		ready := latest.date.Add(day + u.minAge)
		if !ready.After(u.now) {
			source, err := u.download(latest.pin)
			if err != nil {
				return nil, nil, err
			}
			// A replaced file waits again.
			if again := source.modified.Add(u.minAge); again.After(ready) {
				ready = again
			}
			latest.sha256 = source.sha256
		}
		if ready.After(u.now) {
			u.printf("PostgreSQL %s waits until %s",
				latest.version(), ready.Format(time.RFC3339))
			waiting[major] = ready
			continue
		}
		u.printf("PostgreSQL %s is ready and replaces %s",
			latest.version(), current.version())
		latest.build = 1
		wanted[major] = latest.pin
		u.updates = append(u.updates,
			update{from: current, to: latest.pin, released: latest.date})
	}
	return wanted, waiting, nil
}

// checkPin compares a pinned checksum with the published one.
func (u *updater) checkPin(where string, p pin) error {
	sha256, err := u.checksum(p)
	if err != nil {
		return err
	}
	if sha256 != p.sha256 {
		return fmt.Errorf("%s pins PostgreSQL %s with the checksum %s, but the "+
			"published one is %s; a person has to look",
			where, p.version(), p.sha256, sha256)
	}
	return nil
}

// proposal is the branch and the pull request that exist now.
type proposal struct {
	pull *pull
	// pins is empty without a branch.
	pins pins
	// right means that merging the branch gives exactly the wanted versions.
	right bool
	// foreign means that a person changed the branch or opened the pull request.
	foreign bool
}

func (u *updater) readProposal(
	pinned, wanted pins, published map[int]release,
) (proposal, error) {
	var p proposal
	var err error
	if p.pull, err = u.openPull(); err != nil || u.branch == "" {
		return p, err
	}
	if p.pins, err = u.pins(u.branch); err != nil {
		return p, err
	}
	for _, major := range slices.Sorted(maps.Keys(p.pins)) {
		proposed := p.pins[major]
		// A version that is not published any more has no checksum to compare.
		if proposed == pinned[major] ||
			proposed.minor > published[major].minor {
			continue
		}
		if err := u.checkPin("the branch "+branchName, proposed); err != nil {
			return p, err
		}
	}
	merged, err := u.merged()
	if err != nil {
		return p, err
	}
	p.right = maps.Equal(merged, wanted)
	ours, err := u.isOurs(u.branch)
	if err != nil {
		return p, err
	}
	p.foreign = !ours || p.pull != nil && !u.pullIsOurs(p.pull)
	return p, nil
}

// declined checks if a person closed the last pull request, which this command
// made alone, and it had all versions that are ready now. The commit of the
// pull request says so, because people can change its title and text.
func (u *updater) declined() (bool, error) {
	closed, err := u.closedPull()
	if err != nil || closed == nil || !u.pullIsOurs(closed) {
		return false, err
	}
	head, err := u.fetchPull(closed.Number)
	if err != nil {
		return false, err
	}
	if ours, err := u.isOurs(head); err != nil || !ours {
		return false, err
	}
	proposed, err := u.pins(head)
	if err != nil {
		return false, err
	}
	for _, update := range u.updates {
		if proposed[update.to.major] != update.to {
			return false, nil
		}
	}
	return true, nil
}

func (u *updater) leaveToPerson(p proposal) error {
	if p.right && (p.pull != nil || len(u.updates) == 0) {
		u.printf("a person changed %s or its pull request, and the versions "+
			"are right", branchName)
		return nil
	}
	return fmt.Errorf("a person changed %s or its pull request, and it does "+
		"not propose the right versions; finish it, or close the pull request "+
		"and delete the branch", branchName)
}

// propose makes the branch and the pull request equal to what they should be.
func (u *updater) propose(p proposal, wanted pins) error {
	title, body := u.title(), u.body()
	if !p.right {
		err := u.do("push "+branchName+": "+title, func() error {
			return u.push(wanted, title)
		})
		if err != nil {
			return err
		}
	}
	if p.pull == nil {
		return u.do("open the pull request: "+title+"\n\n"+body, func() error {
			return u.createPull(title, body)
		})
	}
	if p.pull.Title == title && sameText(p.pull.Body, body) {
		u.printf("pull request %d is right", p.pull.Number)
		return nil
	}
	return u.do(fmt.Sprintf("change the text of pull request %d: %s\n\n%s",
		p.pull.Number, title, body), func() error {
		return u.editPull(p.pull.Number, title, body)
	})
}

// withdraw removes a proposal, because nothing is ready.
func (u *updater) withdraw(p proposal, reasons string) error {
	if p.pull != nil {
		err := u.do(fmt.Sprintf("close pull request %d: %s",
			p.pull.Number, reasons), func() error {
			return u.closePull(p.pull.Number, reasons)
		})
		if err != nil {
			return err
		}
	}
	if u.branch == "" {
		return nil
	}
	return u.do("delete "+branchName, u.deleteBranch)
}

func closingReasons(
	proposed, pinned pins, published map[int]release, waiting map[int]time.Time,
) string {
	var reasons []string
	for _, major := range slices.Sorted(maps.Keys(proposed)) {
		old, latest := proposed[major], published[major]
		if old.minor <= pinned[major].minor {
			continue
		}
		if old.minor > latest.minor {
			reasons = append(reasons, fmt.Sprintf("PostgreSQL %s is not "+
				"published any more. The latest version is %s.",
				old.version(), latest.version()))
			continue
		}
		until := waiting[major].Format("2006-01-02 15:04 MST")
		if old.minor < latest.minor {
			reasons = append(reasons, fmt.Sprintf("PostgreSQL %s replaces %s, "+
				"and it waits until %s.", latest.version(), old.version(), until))
		} else {
			reasons = append(reasons, fmt.Sprintf("The source of PostgreSQL %s "+
				"was published again, and it waits until %s.",
				old.version(), until))
		}
	}
	if len(reasons) == 0 {
		return "`main` already has these versions."
	}
	return strings.Join(reasons, "\n")
}

// newMajors returns the published major versions that are higher than all
// pinned ones and have no issue, open or closed.
func (u *updater) newMajors(
	pinned pins, published map[int]release,
) ([]int, error) {
	highest := slices.Max(slices.Collect(maps.Keys(pinned)))
	var majors []int
	for _, major := range slices.Sorted(maps.Keys(published)) {
		if major > highest {
			majors = append(majors, major)
		}
	}
	if len(majors) == 0 {
		return nil, nil
	}
	issues, err := u.issues()
	if err != nil {
		return nil, err
	}
	return slices.DeleteFunc(majors, func(major int) bool {
		// People can change the title or the text.
		return slices.ContainsFunc(issues, func(i issue) bool {
			return i.Title == issueTitle(major) ||
				strings.Contains(i.Body, releaseNotes(major))
		})
	}), nil
}

func releaseNotes(major int) string {
	return fmt.Sprintf("https://www.postgresql.org/docs/%d/release.html", major)
}

func issueTitle(major int) string {
	return fmt.Sprintf("PostgreSQL %d is available", major)
}

func (u *updater) announce(major int) error {
	return u.do("open the issue: "+issueTitle(major), func() error {
		return u.createIssue(issueTitle(major), fmt.Sprintf(
			"PostgreSQL %d is [published](%s), and this repository does not "+
				"build it yet. `docs/releasing.md` describes how to add a major "+
				"version.\n\nThis issue is only opened once. Close it if the "+
				"version is not wanted.", major, releaseNotes(major)))
	})
}

func (u *updater) title() string {
	var versions []string
	for _, update := range u.updates {
		versions = append(versions, update.to.version())
	}
	last := len(versions) - 1
	list := versions[last]
	if last > 0 {
		list = strings.Join(versions[:last], ", ") + " and " + list
	}
	return "fix: update PostgreSQL to " + list
}

func (u *updater) body() string {
	var b strings.Builder
	for _, update := range u.updates {
		version := update.to.version()
		fmt.Fprintf(&b, "- PostgreSQL %s replaces %s. It was released on %s: "+
			"[release notes](https://www.postgresql.org/docs/release/%s/).\n",
			version, update.from.version(), update.released.Format(time.DateOnly),
			version)
	}
	b.WriteString("\nThe source has the checksum that postgresql.org " +
		"publishes.\n\n**Merging this publishes the release.** Read the release " +
		"notes first, because some versions need work on existing databases.\n")
	return b.String()
}

// do changes something, or prints what it would change.
func (u *updater) do(what string, change func() error) error {
	if !u.apply {
		u.printf("would %s", what)
		return nil
	}
	u.printf("%s", what)
	return change()
}

func (u *updater) printf(format string, args ...any) {
	fmt.Fprintf(u.out, format+"\n", args...)
}

// sameText ignores differences that GitHub's editor makes.
func sameText(a, b string) bool {
	clean := func(s string) string {
		return strings.TrimSpace(strings.ReplaceAll(s, "\r\n", "\n"))
	}
	return clean(a) == clean(b)
}
