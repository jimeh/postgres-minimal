package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"regexp"
	"strconv"
	"time"
)

// maxDownload is far more than the size of a source archive.
const maxDownload = 256 << 20

// site reads what PostgreSQL publishes.
type site struct {
	client              *http.Client
	versions, downloads string
}

// release is the latest version of a major version. Its pin has no checksum.
type release struct {
	pin
	date time.Time
}

type source struct {
	sha256   string
	modified time.Time
}

var (
	majorFormat    = regexp.MustCompile(`^[1-9][0-9]*$`)
	oldMajorFormat = regexp.MustCompile(`^[6-9]\.[0-9]$`)
	minorFormat    = regexp.MustCompile(`^(0|[1-9][0-9]*)$`)
	checksumFormat = regexp.MustCompile(`^([0-9a-f]{64}) [ *](\S+)\n?$`)
)

func (s *site) published(now time.Time) (map[int]release, error) {
	body, _, err := s.get(s.versions)
	if err != nil {
		return nil, err
	}
	var entries []struct {
		Major       string `json:"major"`
		LatestMinor string `json:"latestMinor"`
		RelDate     string `json:"relDate"`
	}
	if err := json.Unmarshal(body, &entries); err != nil {
		return nil, fmt.Errorf("read %s: %w", s.versions, err)
	}
	releases := map[int]release{}
	for _, entry := range entries {
		// Before PostgreSQL 10, a major version had two parts.
		if oldMajorFormat.MatchString(entry.Major) {
			continue
		}
		date, err := time.Parse(time.DateOnly, entry.RelDate)
		if err != nil || !majorFormat.MatchString(entry.Major) ||
			!minorFormat.MatchString(entry.LatestMinor) {
			return nil, fmt.Errorf("%s has the unexpected entry %+v",
				s.versions, entry)
		}
		if date.After(now) {
			return nil, fmt.Errorf("%s has a release in the future: %+v",
				s.versions, entry)
		}
		major, majorErr := strconv.Atoi(entry.Major)
		minor, minorErr := strconv.Atoi(entry.LatestMinor)
		if _, exists := releases[major]; exists || majorErr != nil ||
			minorErr != nil {
			return nil, fmt.Errorf("%s has the unexpected entry %+v",
				s.versions, entry)
		}
		releases[major] = release{pin{major: major, minor: minor}, date}
	}
	return releases, nil
}

func (s *site) url(p pin) string {
	return fmt.Sprintf("%s/v%s/%s", s.downloads, p.version(), fileName(p))
}

func fileName(p pin) string {
	return "postgresql-" + p.version() + ".tar.bz2"
}

// checksum returns the published checksum of a source archive.
func (s *site) checksum(p pin) (string, error) {
	url := s.url(p) + ".sha256"
	body, _, err := s.get(url)
	if err != nil {
		return "", err
	}
	match := checksumFormat.FindStringSubmatch(string(body))
	if match == nil || match[2] != fileName(p) {
		return "", fmt.Errorf("%s is not the checksum of %s", url, fileName(p))
	}
	return match[1], nil
}

// download gets a source archive and compares it with its published checksum.
func (s *site) download(p pin) (source, error) {
	published, err := s.checksum(p)
	if err != nil {
		return source{}, err
	}
	body, header, err := s.get(s.url(p))
	if err != nil {
		return source{}, err
	}
	modified, err := http.ParseTime(header.Get("Last-Modified"))
	if err != nil {
		return source{}, fmt.Errorf("%s has no valid Last-Modified: %w",
			s.url(p), err)
	}
	sum := sha256.Sum256(body)
	if actual := hex.EncodeToString(sum[:]); actual != published {
		return source{}, fmt.Errorf("%s has the checksum %s, but the published "+
			"one is %s", s.url(p), actual, published)
	}
	return source{sha256: published, modified: modified}, nil
}

func (s *site) get(url string) (_ []byte, _ http.Header, err error) {
	response, err := s.client.Get(url)
	if err != nil {
		return nil, nil, err
	}
	defer func() { _ = response.Body.Close() }()
	if response.StatusCode != http.StatusOK {
		return nil, nil, fmt.Errorf("get %s: %s", url, response.Status)
	}
	body, err := io.ReadAll(io.LimitReader(response.Body, maxDownload+1))
	if err != nil {
		return nil, nil, fmt.Errorf("get %s: %w", url, err)
	}
	if len(body) > maxDownload {
		return nil, nil, fmt.Errorf("%s is too large", url)
	}
	return body, response.Header, nil
}
