EMACS ?= emacs
DEPS_DIR ?= .deps
DEPS ?= $(DEPS_DIR)/agent-shell $(DEPS_DIR)/acp $(DEPS_DIR)/shell-maker $(DEPS_DIR)/vui
# Optional: its tests use it when it's there (a diagram's source coloured).
TEST_DEPS ?= $(DEPS_DIR)/mermaid-mode
LOAD_PATH = -L . $(addprefix -L ,$(DEPS))

ELS = $(filter-out agent-ui-autoloads.el,$(sort $(wildcard agent-ui*.el)))
TEST_FILES = tests/agent-ui-test-helper.el $(sort $(wildcard tests/*-tests.el))

BATCH = $(EMACS) -Q --batch --eval '(setq load-prefer-newer t)' $(LOAD_PATH)

.PHONY: all deps media-deps compile lint package-lint checkdoc melpazoid test catalog media clean

all: compile lint test

# The dependencies, cloned once into .deps/ (or point DEPS at your own).
deps:
	@mkdir -p $(DEPS_DIR)
	@test -d $(DEPS_DIR)/agent-shell || git clone --depth 1 https://github.com/xenodium/agent-shell $(DEPS_DIR)/agent-shell
	@test -d $(DEPS_DIR)/acp || git clone --depth 1 https://github.com/xenodium/acp.el $(DEPS_DIR)/acp
	@test -d $(DEPS_DIR)/shell-maker || git clone --depth 1 https://github.com/xenodium/shell-maker $(DEPS_DIR)/shell-maker
	@test -d $(DEPS_DIR)/vui || git clone --depth 1 https://github.com/d12frosted/vui.el $(DEPS_DIR)/vui
	@test -d $(DEPS_DIR)/mermaid-mode || git clone --depth 1 https://github.com/abrochard/mermaid-mode $(DEPS_DIR)/mermaid-mode
	@test -d $(DEPS_DIR)/package-lint || git clone --depth 1 https://github.com/purcell/package-lint $(DEPS_DIR)/package-lint

# The screenshots' theme (scripts/media.sh).
media-deps: deps
	@test -d $(DEPS_DIR)/doom-themes || git clone --depth 1 https://github.com/doomemacs/themes $(DEPS_DIR)/doom-themes

# Every file byte-compiled, a warning an error: the package's, then its
# tests' (not in the package, nor checked by MELPA: kept as clean).
compile:
	$(BATCH) --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile $(ELS)
	$(BATCH) -L tests $(addprefix -L ,$(wildcard $(TEST_DEPS))) \
	  --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile $(wildcard tests/*.el)

lint: package-lint checkdoc

package-lint:
	$(BATCH) -L $(DEPS_DIR)/package-lint \
	  --eval "(require 'package)" \
	  --eval "(add-to-list 'package-archives '(\"melpa\" . \"https://melpa.org/packages/\") t)" \
	  --eval "(package-initialize)" \
	  --eval "(unless package-archive-contents (package-refresh-contents))" \
	  --eval "(require 'package-lint)" \
	  --eval "(setq package-lint-main-file \"agent-ui.el\")" \
	  -f package-lint-batch-and-exit $(ELS)

# The checks MELPA's reviewers run on its recipe (needs Docker), as CI does
# (scripts/melpazoid.sh): a warning fails it.
melpazoid:
	DEPS_DIR=$(DEPS_DIR) scripts/melpazoid.sh

checkdoc:
	$(BATCH) -l scripts/checkdoc-batch.el $(ELS)

# The tests, out of reach of the user's Emacs server: in a socket folder
# of their own, the user's watched (scripts/test.sh).
# On a Mac with Docker running, in a container (scripts/test-docker.sh);
# TESTS_ON=local: on the Mac.
test:
	scripts/test-docker.sh scripts/test.sh $(BATCH) -L tests $(addprefix -L ,$(wildcard $(TEST_DEPS))) -- $(TEST_FILES)

# The built-in types' entries in the catalog, written to agent-ui-catalog.el
# (scripts/catalog.el): run after changing a type; a test checks it.
catalog:
	$(BATCH) -l scripts/catalog.el

# The README's screenshots and GIFs, made again (macOS; see scripts/media.sh).
media:
	scripts/media.sh

clean:
	rm -f *.elc tests/*.elc test-results.xml
