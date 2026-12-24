#!/usr/bin/env python3
"""Tests/AlkuMCPTests/McpWriteExpected.swift from what testWhatIsAskedAndSent recorded:
ALKUGRAM_MCP_RECORD=<file> LANG=en_US.UTF-8, only that test; then this with <file>. Read the difference through before committing."""
import json, os, sys

record = json.load(open(sys.argv[1]))
out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../Tests/AlkuMCPTests/McpWriteExpected.swift")
quoted = lambda text: '"' + "".join({"\\": "\\\\", '"': '\\"', "\n": "\\n", "\r": "\\r", "\t": "\\t", "\ufeff": "\\u{FEFF}"}.get(c, c) for c in text) + '"'
bad = [name for name, lines in record.items() if any(line.startswith("ERROR") for line in lines)]
if bad: sys.exit("failed while recording: " + ", ".join(bad))
lines = ["// Made by scripts/write-mcp-expected.py from a recording of the tests. ? the window, > a request, ! an action of the window, + a file, = the answer.", "", "enum McpWriteExpected {", "    static let all: [String: [String]] = {", "        var all: [String: [String]] = [:]"]
lines += ["        all[%s] = [%s]" % (quoted(name), ", ".join(map(quoted, record[name]))) for name in sorted(record)]
lines += ["        return all", "    }()", "}", ""]
open(out, "w").write("\n".join(lines))
print(len(record), "calls")
