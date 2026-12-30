// Command update-postgresql opens a pull request when there is a new minor
// version of PostgreSQL or a new version of a library in the archives, and an
// issue when there is a new major version of PostgreSQL.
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
	// problems need a person, but do not stop the other updates.
	problems []error
	out      io.Writer
}

// update is a version that is ready.
type update struct {
	// name is PostgreSQL or a library.
	name, version, text string
	// in checks if pins have this version.
	in func(pins) bool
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

func (u *updater) run() error {
	err := u.update()
	return errors.Join(append(u.problems, err)...)
}

// update reads and checks the whole state first, and only then changes something.
func (u *updater) update() error {
	if err := u.fetch(); err != nil {
		return err
	}
	pinned, err := u.pins(u.main)
	if err != nil {
		return err
	}
	if len(pinned.postgres) == 0 {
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
	libraries, err := u.findLibraryUpdates(pinned, &wanted, waiting)
	if err != nil {
		return err
	}
	proposal, err := u.readProposal(pinned, wanted, published, libraries)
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
			closingReasons(proposal.pins, pinned, published, libraries, waiting))
	}
}

// findUpdates returns the versions that main should pin, and until when a
// version that is newer, but not ready, has to wait. The keys of waiting are
// names as in update, with the major version of PostgreSQL.
func (u *updater) findUpdates(
	pinned pins, published map[int]release,
) (wanted pins, waiting map[string]time.Time, err error) {
	wanted, waiting = pinned.clone(), map[string]time.Time{}
	for _, major := range slices.Sorted(maps.Keys(pinned.postgres)) {
		current := pinned.postgres[major]
		latest, ok := published[major]
		if !ok {
			return pins{}, nil, fmt.Errorf(
				"postgresql.org does not list PostgreSQL %d", major)
		}
		if current.minor > latest.minor {
			return pins{}, nil, fmt.Errorf("main pins PostgreSQL %s, but the "+
				"published version is %s; a person has to look",
				current.version(), latest.version())
		}
		if err := u.checkPin("main", current); err != nil {
			return pins{}, nil, err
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
				return pins{}, nil, err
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
			waiting[postgresName(major)] = ready
			continue
		}
		u.printf("PostgreSQL %s is ready and replaces %s",
			latest.version(), current.version())
		latest.build = 1
		wanted.postgres[major] = latest.pin
		u.updates = append(u.updates, update{
			name: "PostgreSQL", version: latest.version(),
			text: fmt.Sprintf("PostgreSQL %s replaces %s. It was released on %s: "+
				"[release notes](https://www.postgresql.org/docs/release/%s/).",
				latest.version(), current.version(),
				latest.date.Format(time.DateOnly), latest.version()),
			in: func(p pins) bool { return p.postgres[major] == latest.pin },
		})
	}
	return wanted, waiting, nil
}

func postgresName(major int) string { return fmt.Sprintf("PostgreSQL %d", major) }

// findLibraryUpdates adds the libraries that are ready to the wanted pins, and
// returns what is published. A new library gives every archive a new build.
func (u *updater) findLibraryUpdates(
	pinned pins, wanted *pins, waiting map[string]time.Time,
) (map[string]libraryReleases, error) {
	published := map[string]libraryReleases{}
	changed := false
	for i, current := range pinned.libraries {
		releases, err := u.libraryReleases(current)
		if err != nil {
			return nil, err
		}
		published[current.name] = releases
		if err := releases.check("main", current); err != nil {
			return nil, err
		}
		latest := releases.latest(current)
		if latest.tag == current.tag {
			u.printf("%s is the latest version", current)
			continue
		}
		if ready := latest.changed.Add(u.minAge); ready.After(u.now) {
			u.printf("%s waits until %s", latest, ready.Format(time.RFC3339))
			waiting[current.name] = ready
			continue
		}
		if !digestFormat.MatchString(latest.sha256) {
			u.problems = append(u.problems, fmt.Errorf("%s has no source file "+
				"with a checksum on GitHub; %s stays until it has one, or until "+
				"there is a newer version", latest, current.version()))
			continue
		}
		u.printf("%s is ready and replaces %s", latest, current.version())
		changed = true
		wanted.libraries[i] = latest.library
		u.updates = append(u.updates, update{
			name: latest.title(), version: latest.version(),
			text: fmt.Sprintf("%s replaces %s. It was released on %s: "+
				"[release notes](https://github.com/%s/releases/tag/%s).",
				latest, current.version(), latest.published.Format(time.DateOnly),
				latest.repository, latest.tag),
			in: func(p pins) bool {
				return slices.Contains(p.libraries, latest.library)
			},
		})
	}
	if changed {
		for major, p := range wanted.postgres {
			if p == pinned.postgres[major] {
				p.build++
				wanted.postgres[major] = p
			}
		}
	}
	return published, nil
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
	libraries map[string]libraryReleases,
) (proposal, error) {
	var p proposal
	var err error
	if p.pull, err = u.openPull(); err != nil || u.branch == "" {
		return p, err
	}
	if p.pins, err = u.pins(u.branch); err != nil {
		return p, err
	}
	for _, major := range slices.Sorted(maps.Keys(p.pins.postgres)) {
		proposed := p.pins.postgres[major]
		// A version that is not published any more has no checksum to compare.
		if proposed.version() == pinned.postgres[major].version() ||
			proposed.minor > published[major].minor {
			continue
		}
		if err := u.checkPin("the branch "+branchName, proposed); err != nil {
			return p, err
		}
	}
	for _, proposed := range p.pins.libraries {
		releases := libraries[proposed.name]
		// Without a file there is no checksum to compare, and it is not wanted.
		if releases[proposed.tag].sha256 == "" {
			continue
		}
		if err := releases.check("the branch "+branchName, proposed); err != nil {
			return p, err
		}
	}
	merged, err := u.merged()
	if err != nil {
		return p, err
	}
	p.right = merged.equal(wanted)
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
		if !update.in(proposed) {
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
	proposed, pinned pins, published map[int]release,
	libraries map[string]libraryReleases, waiting map[string]time.Time,
) string {
	var reasons []string
	for _, old := range proposed.libraries {
		if slices.Contains(pinned.libraries, old) {
			continue
		}
		latest := libraries[old.name].latest(old)
		until := waiting[old.name].Format("2006-01-02 15:04 MST")
		switch {
		case waiting[old.name].IsZero() && !digestFormat.MatchString(latest.sha256):
			reasons = append(reasons, fmt.Sprintf(
				"%s has no source file with a checksum.", latest))
		case waiting[old.name].IsZero():
			reasons = append(reasons, fmt.Sprintf(
				"%s is not published any more, or `main` has a newer one.", old))
		case latest.tag == old.tag:
			reasons = append(reasons, fmt.Sprintf("The source of %s was "+
				"published again, and it waits until %s.", old, until))
		default:
			reasons = append(reasons, fmt.Sprintf("%s replaces %s, and it waits "+
				"until %s.", latest, old.version(), until))
		}
	}
	for _, major := range slices.Sorted(maps.Keys(proposed.postgres)) {
		old, latest := proposed.postgres[major], published[major]
		if old.minor <= pinned.postgres[major].minor {
			continue
		}
		if old.minor > latest.minor {
			reasons = append(reasons, fmt.Sprintf("PostgreSQL %s is not "+
				"published any more. The latest version is %s.",
				old.version(), latest.version()))
			continue
		}
		until := waiting[postgresName(major)].Format("2006-01-02 15:04 MST")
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
	highest := slices.Max(slices.Collect(maps.Keys(pinned.postgres)))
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
	var parts []string
	for i, update := range u.updates {
		if i > 0 && update.name == u.updates[i-1].name {
			parts[len(parts)-1] += " and " + update.version
			continue
		}
		parts = append(parts, update.name+" to "+update.version)
	}
	return "fix: update " + strings.Join(parts, ", ")
}

func (u *updater) body() string {
	var b strings.Builder
	for _, update := range u.updates {
		b.WriteString("- " + update.text + "\n")
	}
	b.WriteString("\nThe sources have the checksums that postgresql.org and " +
		"GitHub publish.\n\n**Merging this publishes the release.** Read the release " +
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
