package main

import (
	"cmp"
	"fmt"
	"maps"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

const librariesFile = "build/libraries"

// openSSL stays on its pinned branch, because only some have long support.
const openSSL = "openssl"

// library is a line of librariesFile.
type library struct {
	name, repository, tag, sha256 string
}

var libraryFormat = regexp.MustCompile(
	`^([a-z0-9]+) ([\w-]+/[\w-]+) ((?:[a-z0-9]+-|v)[0-9]+(?:\.[0-9]+)+) ([0-9a-f]{64})$`)

func parseLibraries(content string) ([]library, error) {
	var libraries []library
	for line := range strings.Lines(content) {
		match := libraryFormat.FindStringSubmatch(strings.TrimSuffix(line, "\n"))
		if match == nil {
			return nil, fmt.Errorf("%s has the unexpected line %q",
				librariesFile, line)
		}
		libraries = append(libraries, library{match[1], match[2], match[3], match[4]})
	}
	return libraries, nil
}

func librariesContent(libraries []library) string {
	var b strings.Builder
	for _, l := range libraries {
		fmt.Fprintln(&b, l.name, l.repository, l.tag, l.sha256)
	}
	return b.String()
}

func (l library) title() string {
	if l.name == openSSL {
		return "OpenSSL"
	}
	return l.name
}

func (l library) String() string { return l.title() + " " + l.version() }

func (l library) prefix() string {
	return l.tag[:strings.IndexAny(l.tag, "-v")+1]
}

func (l library) version() string { return strings.TrimPrefix(l.tag, l.prefix()) }

func (l library) numbers() []int {
	var numbers []int
	for part := range strings.SplitSeq(l.version(), ".") {
		number, _ := strconv.Atoi(part)
		numbers = append(numbers, number)
	}
	return numbers
}

type libraryRelease struct {
	// library has no checksum if the source file or its digest is missing.
	library
	// changed is the last change of the file, or the publication.
	published, changed time.Time
}

// libraryReleases has the published versions of a library by tag.
type libraryReleases map[string]libraryRelease

// libraryReleases reads the last releases on GitHub.
func (r *repository) libraryReleases(pinned library) (libraryReleases, error) {
	var found []struct {
		Tag        string    `json:"tag_name"`
		Draft      bool      `json:"draft"`
		Prerelease bool      `json:"prerelease"`
		Published  time.Time `json:"published_at"`
		Assets     []struct {
			Name    string    `json:"name"`
			Digest  string    `json:"digest"`
			Updated time.Time `json:"updated_at"`
		} `json:"assets"`
	}
	if err := r.gh(nil, &found, "repos/"+pinned.repository+
		"/releases?per_page=100"); err != nil {
		return nil, err
	}
	releases := libraryReleases{}
	for _, entry := range found {
		l := library{name: pinned.name, repository: pinned.repository, tag: entry.Tag}
		// Other tags are for other things, such as test versions.
		if entry.Draft || entry.Prerelease ||
			!strings.HasPrefix(l.tag, pinned.prefix()) ||
			!versionFormat.MatchString(strings.TrimPrefix(l.tag, pinned.prefix())) {
			continue
		}
		release := libraryRelease{l, entry.Published, entry.Published}
		file := l.name + "-" + l.version() + ".tar.gz"
		for _, asset := range entry.Assets {
			if asset.Name != file {
				continue
			}
			release.sha256 = strings.TrimPrefix(asset.Digest, "sha256:")
			// A replaced file waits again.
			if asset.Updated.After(release.changed) {
				release.changed = asset.Updated
			}
		}
		releases[l.tag] = release
	}
	return releases, nil
}

var (
	versionFormat = regexp.MustCompile(`^[0-9]+(\.[0-9]+)+$`)
	digestFormat  = regexp.MustCompile(`^[0-9a-f]{64}$`)
)

// check compares a pinned checksum with the published one.
func (r libraryReleases) check(where string, l library) error {
	published, exists := r[l.tag]
	if !exists {
		return fmt.Errorf("%s pins %s, but %s has no such release; a person has "+
			"to look", where, l, l.repository)
	}
	if published.sha256 != l.sha256 {
		return fmt.Errorf("%s pins %s with the checksum %s, but the published "+
			"one is %q; a person has to look", where, l, l.sha256, published.sha256)
	}
	return nil
}

// latest returns the highest version that can replace this one.
func (r libraryReleases) latest(l library) libraryRelease {
	candidates := slices.DeleteFunc(slices.Collect(maps.Values(r)),
		func(candidate libraryRelease) bool {
			return l.name == openSSL &&
				!slices.Equal(candidate.numbers()[:2], l.numbers()[:2])
		})
	if len(candidates) == 0 {
		return libraryRelease{library: l}
	}
	return slices.MaxFunc(candidates, func(a, b libraryRelease) int {
		return cmp.Or(slices.Compare(a.numbers(), b.numbers()),
			cmp.Compare(a.tag, b.tag))
	})
}
