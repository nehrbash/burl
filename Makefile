HEARTH ?= ../hearth
HELPERS = %fixture.scm %fixtures.scm %-driver.scm %/adapter.scm %/bar_hang.scm %/render-panel.scm
DESKTOP_TESTS = $(filter-out $(HELPERS),$(wildcard hearth/tests/*.scm))

.PHONY: check check-cli check-hyprland check-desktop
check: check-cli check-hyprland check-desktop

check-cli:
	cmake -S . -B build/cli-check -G Ninja -DVERSION=0 -DGIT_REVISION=dev
	ninja -C build/cli-check
	ctest --test-dir build/cli-check --output-on-failure

check-hyprland:
	@for file in tests/hyprland-*.lua; do lua "$$file" || exit 1; done

check-desktop:
	@cd hearth && for file in $(DESKTOP_TESTS:hearth/%=%); do \
	  guile --no-auto-compile -L "$(abspath $(HEARTH))/scheme" -L scheme -L tests "$$file" \
	    || exit 1; \
	done
