package core

import (
	"bytes"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"testing"

	"github.com/metacubex/mihomo/config"
	"go.yaml.in/yaml/v3"
)

func TestRestoreLoadConfigRejectsZeroByteFile(t *testing.T) {
	for _, name := range []string{"config.yaml", "profile with spaces %s.yaml"} {
		t.Run(name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), name)
			if err := os.WriteFile(path, nil, 0o600); err != nil {
				t.Fatal(err)
			}

			cfg, err := loadConfig(path)
			if cfg != nil {
				t.Fatal("loadConfig returned a config for a zero-byte file")
			}
			want := fmt.Sprintf("configuration file %s is empty", path)
			if err == nil || err.Error() != want {
				t.Fatalf("loadConfig error = %v, want %q", err, want)
			}
			info, statErr := os.Stat(path)
			if statErr != nil {
				t.Fatal(statErr)
			}
			if info.Size() != 0 {
				t.Fatalf("loadConfig rewrote the zero-byte file: size = %d", info.Size())
			}
		})
	}
}

func TestRestoreLoadConfigPreservesFileErrors(t *testing.T) {
	for _, name := range []string{"missing", "directory"} {
		t.Run(name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "config.yaml")
			if name == "directory" {
				if err := os.Mkdir(path, 0o700); err != nil {
					t.Fatal(err)
				}
			}
			_, readErr := os.ReadFile(path)
			var want *os.PathError
			if !errors.As(readErr, &want) {
				t.Fatalf("fixture read error = %v, want a path error", readErr)
			}

			cfg, err := loadConfig(path)
			if cfg != nil {
				t.Fatal("loadConfig returned a config for an unreadable path")
			}
			var got *os.PathError
			if !errors.As(err, &got) {
				t.Fatalf("loadConfig error = %v, want a path error", err)
			}
			if got.Path != path || !errors.Is(err, want.Err) {
				t.Fatalf("loadConfig error = %v, want path %q and cause %v", err, path, want.Err)
			}
			if name == "missing" && !errors.Is(err, os.ErrNotExist) {
				t.Fatalf("loadConfig error = %v, want os.ErrNotExist", err)
			}
		})
	}
}

func TestRestoreLoadConfigPreservesDecodeErrors(t *testing.T) {
	for _, tc := range []struct {
		name      string
		content   string
		typeError bool
	}{
		{name: "malformed", content: "proxies: [unterminated\n"},
		{name: "whitespace_before_malformed", content: "  \n\nproxies: [unterminated\n"},
		{name: "integer_type", content: "mixed-port: not-a-port\n", typeError: true},
		{name: "boolean_type", content: "allow-lan: not-a-boolean\n", typeError: true},
		{name: "list_type", content: "proxies: not-a-list\n", typeError: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			content := []byte(tc.content)
			raw, wantErr := config.UnmarshalRawConfig(content)
			if wantErr == nil || raw != nil {
				t.Fatal("fixture must fail decoding before full configuration parsing")
			}
			path := filepath.Join(t.TempDir(), "config.yaml")
			if err := os.WriteFile(path, content, 0o600); err != nil {
				t.Fatal(err)
			}

			cfg, err := loadConfig(path)
			if cfg != nil {
				t.Fatal("loadConfig returned a config for invalid YAML")
			}
			if err == nil || err.Error() != wantErr.Error() {
				t.Fatalf("loadConfig error = %v, want decode error %v", err, wantErr)
			}
			if tc.typeError {
				var typeErr *yaml.TypeError
				if !errors.As(err, &typeErr) {
					t.Fatalf("loadConfig error type = %T, want *yaml.TypeError", err)
				}
			}
			after, readErr := os.ReadFile(path)
			if readErr != nil || !bytes.Equal(after, content) {
				t.Fatalf("loadConfig changed the fixture: content = %q, error = %v", after, readErr)
			}
		})
	}
}

func TestRestoreRawConfigEmptyYAMLBytesAreDecodeOnly(t *testing.T) {
	for _, tc := range []struct {
		name    string
		content []byte
	}{
		{name: "nil"},
		{name: "zero_length", content: []byte{}},
		{name: "whitespace", content: []byte("  \n\n")},
		{name: "comment_only", content: []byte("# no profile\n")},
	} {
		t.Run(tc.name, func(t *testing.T) {
			raw, err := config.UnmarshalRawConfig(tc.content)
			if err != nil || raw == nil {
				t.Fatalf("UnmarshalRawConfig = %v, %v; want decoded defaults", raw, err)
			}
		})
	}
}
