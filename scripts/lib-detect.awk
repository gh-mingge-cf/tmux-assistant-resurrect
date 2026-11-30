# Shared awk assistant detector.
#
# Loaded by save-assistant-sessions.sh together with its process-tree program.
# Tests set classify_only=1 to exercise this exact production implementation
# without maintaining another copy of the patterns.

# Mirrors cursor_runtime_prefix in lib-detect.sh: `--` node flags from
# word[i] on, then the launcher's absolute <package>/index.js.
function cursor_runtime_prefix(i) {
	for (; i <= n; i++) {
		if (word[i] ~ /^\/.*\/index\.js$/) return 1
		if (word[i] !~ /^--./) return 0
	}
	return 0
}

function detect_tool(line) {
	# Whole-array `delete word` is an extension, not POSIX awk. Clear entries
	# individually so repeated classifications also work with older BSD awk.
	for (word_index in word) delete word[word_index]
	sub(/^[ \t]+/, "", line)
	n = split(line, word, /[ \t]+/)
	if (n < 1) return ""

	first = word[1]
	sub(/^.*\//, "", first)
	# Native-install Claude exec'd by its versioned path: see detect_tool in
	# lib-detect.sh.
	if (word[1] ~ /\/claude\/versions\/[0-9]/) first = "claude"
	tool_at = 1
	if (first == "claude" || first == "copilot" || first == "opencode" ||
	    first == "codex" || first == "pi" || first == "omp" || first == "grok" || first == "agy") {
		tool = first
	} else if (first == "cursor-agent") {
		tool = "cursor"
	} else if (first == "codebuddy" || first == "codebuddy-code") {
		tool = "codebuddy"
	} else if (first == "agent" && cursor_runtime_prefix(2)) {
		tool = "cursor"
	} else if (first == "node" || first == "nodejs" || first == "bun" ||
	           first == "deno" || first == "bash" || first == "sh" ||
	           first == "dash" || first == "ksh" || first == "zsh") {
		if (n < 2) return ""
		tool = word[2]
		sub(/^.*\//, "", tool)
		if (tool == "cursor-agent") {
			tool = "cursor"
		} else if (tool == "codebuddy" || tool == "codebuddy-code" || tool == "cbc") {
			tool = "codebuddy"
		} else if (tool == "agent" && cursor_runtime_prefix(3)) {
			tool = "cursor"
		} else if (!(tool == "claude" || tool == "copilot" || tool == "opencode" ||
		             tool == "codex" || tool == "pi" || tool == "omp" || tool == "grok" || tool == "agy")) return ""
		tool_at = 2
	} else {
		return ""
	}

	if (tool == "opencode" && word[tool_at + 1] == "run") return ""
	if (tool == "omp" && word[tool_at + 1] ~ /^__omp_worker_/) return ""
	# Mirrors the CodeBuddy exclusions in lib-detect.sh.
	if (tool == "codebuddy") {
		if (word[tool_at + 1] ~ /^(config|mcp|sandbox|plugin|project|doctor|update|install|cleanup|daemon|ps|logs|attach|kill|stop|rm|respawn|agents|auto-mode)$/) return ""
		if (word[tool_at + 1] == "--serve" && word[tool_at + 2] == "--teammate-mode") return ""
	}
	return tool
}

classify_only {
	detected_tool = detect_tool($0)
	if (detected_tool != "") print detected_tool
	next
}
