SHELL := /bin/bash
export LINT_LEVEL ?= Information

.PHONY: all test lint clean
all: test

test:
	@set -e; for suite in tests/*.lua; do \
		nvim --headless -u NONE -i NONE --cmd 'set rtp^=.' -c "luafile $$suite"; \
	done

# Check the runtime on PATH. LuaLS can leave diagnostics from a previous
# invocation in its log directory, so each run gets a private directory.
lint:
	@set -eu; \
	logs=$$(mktemp -d); \
	trap 'rm -rf -- "$$logs"' EXIT; \
	VIMRUNTIME=$$(nvim --headless -u NONE -i NONE -c 'lua io.write(vim.env.VIMRUNTIME)' -c qa); \
	export VIMRUNTIME; \
	lua-language-server --check "$$PWD" --checklevel="$$LINT_LEVEL" --logpath="$$logs"; \
	if [[ -s "$$logs/check.json" ]]; then cat "$$logs/check.json"; exit 1; fi

clean:
	@rm -f -- doc/tags
