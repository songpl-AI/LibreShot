.PHONY: check lint list

check: lint
	python3 -B tests/LocalUpgradeChecks.py
	bash tests/run-capture-export-pixel-checks.sh
	bash tests/run-line-annotation-checks.sh
	bash tests/run-save-permission-checks.sh
	bash tests/run-selection-move-checks.sh
	bash tests/run-long-capture-engine-checks.sh
	bash tests/diagnostics/run-upward-probe.sh --require-continuity

lint:
	git diff --check HEAD --
	python3 -B scripts/lint.py
	python3 -B scripts/check_sandbox.py

list:
	@printf '%s\n' tests/run-*.sh tests/diagnostics/run-*.sh
