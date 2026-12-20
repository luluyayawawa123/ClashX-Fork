package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestCountryDatabase(t *testing.T) {
	bad := filepath.Join(t.TempDir(), "bad.mmdb")
	if err := os.WriteFile(bad, []byte("<html>download failed</html>"), 0600); err != nil {
		t.Fatal(err)
	}
	if databaseEpoch(bad) != 0 || databaseEpoch(bad+".missing") != 0 {
		t.Fatal("accepted invalid database")
	}
	if path := os.Getenv("COUNTRY_DB"); path != "" {
		epoch := databaseEpoch(path)
		if epoch <= 0 {
			t.Fatal("invalid bundled database")
		}
		t.Log("database build epoch", epoch)
	}
}
