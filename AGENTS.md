# Agent UI - Project Guidelines

Agent UI is an Emacs Lisp package: a canvas in Emacs where coding agents running in
[agent-shell](https://github.com/xenodium/agent-shell) show their work. This file is for agents working **on** this
repository. The guide for agents **using** Agent UI is [skills/agent-ui/SKILL.md](skills/agent-ui/SKILL.md). It ships
with the package and every agent with a canvas reads it, so change it only when what agents are told changes.

## Communication norms

PR and issue conversations are human relationships. The maintainer prefers talking directly to humans.

When contributing:

- Write your own PR descriptions and issue comments. Don't have AI generate them.
- If you used AI to research something, summarize the findings in your own words and give your level of endorsement
  rather than pasting AI output verbatim. Concise, human-written summaries save the maintainer from having to parse
  lengthy generated text.
- Review all code in your PR yourself and vouch for its quality.

## Contributing

This is an Emacs Lisp project. See [CONTRIBUTING.md](CONTRIBUTING.md) for style guidelines, code checks, documentation
and testing. Please adhere to these guidelines.

In short, before a change is done:

- `make deps` once, then `make compile` (warnings are errors, the tests' too), `make lint` (package-lint and checkdoc)
  and `make test` all pass. CI runs them on Emacs 29.1, 30.2, 31.1 and a snapshot, so use nothing newer than Emacs 29.1
  without a fallback.
- A type's documentation, properties or example changed: `make catalog`, which writes them to `agent-ui-catalog.el`
  (the catalog given without loading every type's file, as a session starts). A test fails until it's run.
- The change comes with tests (`tests/agent-ui-FILE-tests.el`). A fix comes with a test that fails without it.
- Tests run with `make test`, in `emacs -Q --batch`. Don't load the test files into a running Emacs: the test helper
  points `user-emacs-directory` at a temp folder and advises image functions.
- On a Mac with Docker running, `make test` runs them in a Linux container. `TESTS_ON=local make test` runs them on the
  Mac, for a change to what differs there: CI doesn't ([CONTRIBUTING.md](CONTRIBUTING.md#on-a-mac-in-docker)).
- A change to what agents send or get back (a type, a property, an operation, a reply) updates [docs/](docs/) and the
  skill ([skills/agent-ui/](skills/agent-ui/)) with it. The tests check that the skill covers every type and that its
  examples run.
- Components are plists (`plist-get`), not alists. Only `agent-ui.el` loads with Emacs; everything else loads when first
  used, so don't make Emacs's startup load more.
- A new file starts with the header the others have, with `;; Assisted-by: TOOL:MODEL` under its Author line when an
  AI tool helped write it.
