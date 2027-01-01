.PHONY: help setup up services-up down clean clobber status logs shell test lint console pull-xml pull-xml-test fetch-nsw fetch-vic fetch-sa fetch-act check-nsw check-vic check-sa update-nsw update-vic update-sa update-wa update-act update-nt

help: ## Show this help (the default target)
	@grep -hE '^[a-zA-Z0-9_.-]+:.*## ' $(MAKEFILE_LIST) | \
	  awk 'BEGIN {FS = ":.*## "}; {printf "  %-12s %s\n", $$1, $$2}'

# For running the specs and scripts on the host. mise is preferred, rbenv works too; both read .ruby-version (mise via
# mise.toml). bin/setup can't install Ruby itself, as it needs Ruby to run.
setup: services-up ## Install Ruby (with mise or rbenv), gems, config and ../rblib, and start MySQL, to work on the host
	@if command -v mise >/dev/null; then mise trust && mise install && mise exec -- bin/setup; \
	elif command -v rbenv >/dev/null; then rbenv install --skip-existing && rbenv exec ruby bin/setup; \
	else echo "Install mise (https://mise.jdx.dev) or rbenv first" >&2; exit 1; fi

# The stack is defined in .devcontainer/compose.yaml (see "Docker development environment" in AGENTS.md).
# --wait returns once every service passes its healthcheck, so the next command can use them straight away.
# Runs a command in the app container, or in a fresh one if it has stopped. The fresh one skips compose.yaml's setup
# (gems, rblib, configuration.yml), which suits a shell for debugging a failed start
in_app = if [ -n "$$(docker compose ps -q --status running app)" ]; then docker compose exec app $(1); else docker compose run --rm app $(1); fi
# Runs a command in the app container, starting the stack first if needed so that setup has run
in_ready_app = docker compose up --wait -d app && docker compose exec app $(1)

up: ## Start MySQL and a Ruby container with the gems installed, once ready (then make shell)
	docker compose up --build --wait -d
services-up: ## Start the test MySQL only, for running specs on the host
	docker compose up --build --wait -d mysql
down: ## Stop and remove the containers, keeping the data
	docker compose down --remove-orphans
# Everything this checkout built, so the next `make up` rebuilds from scratch. The data is kept.
# VS Code's dev container builds its own images on top of compose's. Only this project's containers say which
# they are, so they're noted before `down` removes them.
clean: ## Remove containers, built images (VS Code's too), gems, the rblib clone, tmp and logs, keeping the data
	p=$$(docker compose config | sed -n 's/^name: //p'); \
	vsc=$$(docker ps -a --filter "label=com.docker.compose.project=$$p" --format '{{.Image}}' | grep '^vsc-' | sort -u); \
	docker compose down --remove-orphans --rmi local && \
	docker volume rm --force "$${p}_bundle" "$${p}_rblib" && \
	{ [ -z "$$vsc" ] || docker rmi --force $$vsc; }
	git clean -fdX -- tmp log coverage # gitignored files only, so tracked placeholders stay
# Reaches past this checkout, for after switching branches or changing dependencies. Other projects lose only
# download and build time, as volumes (where their databases live) are never pruned.
clobber: clean ## Also remove the data, then all stopped containers, unused images and build cache machine-wide
	docker compose down --volumes
	@echo "Pruning stopped containers, unused images and build cache from ALL projects (volumes are kept)"
	docker system prune --all --force
status: ## Show each container's health and the host ports it's published on
	@docker compose ps -a --format 'table {{.Service}}\t{{.Status}}\t{{.Ports}}'
logs: ## Follow the logs of every container (or SERVICE=app for one)
	docker compose logs -f $(SERVICE)
shell: ## Open a shell in the app container, or in a fresh one if it has stopped (e.g. after a failed start)
	@$(call in_app,bash)
# The specs recreate their tables before each run, so there's no database to reset first
test: ## Run the specs as CI does, in the app container (ARGS=spec/lib/name_spec.rb:42 to narrow)
	@$(call in_ready_app,bundle exec rspec $(ARGS))
lint: ## Run RuboCop in the app container (ARGS=<paths> to narrow); CI doesn't run it yet
	@$(call in_ready_app,bundle exec rubocop $(ARGS))
console: ## Open IRB with the parser's lib loaded, in the app container
	@$(call in_ready_app,script/console)
# A Go tool that runs on the host, as it writes to tmp/pwdata here. Needs Go (see tools/pull-xml/go.mod). Make takes
# any --option for itself, so the year is a variable, not make pull-xml --year=2025. With no YEAR and no --from or
# --year in ARGS it pulls every day the server has.
SOURCE ?= origxml scrapedxml
pull_xml_range = $(if $(or $(YEAR),$(findstring --from,$(ARGS)),$(findstring --year,$(ARGS))),,--all)
pull-xml: ## Copy production's XML for every year into tmp/pwdata (YEAR=2025 for one, SOURCE=origxml, ARGS=--dry-run)
	@cd tools/pull-xml && for source in $(SOURCE); do go run . --source=$$source $(pull_xml_range) $(if $(YEAR),--year=$(YEAR)) $(ARGS) || exit 1; done
pull-xml-test: ## Run the pull-xml tool's Go tests, with the race detector
	@cd tools/pull-xml && go test -race ./...

# For production and staging: run from the release's openaustralia-parser folder. Saves into xml_path/orig, which on
# the server is twfy's RAWDATA. With no FROM, the current month so far; ALL=1 for every day since 2010; FROM and TO
# take YYYY-MM-DD, today or yesterday. Only days missing or changed are fetched: FORCE=1 fetches every day again,
# PROOF=1 also the days still saved as a proof. A check covers every day since 2010 unless given FROM.
fetch-nsw: ## Fetch missing or changed NSW days this month (ALL=1 since 2010, FROM= TO=, FORCE=1, PROOF=1)
fetch-vic: ## Fetch missing or changed Victorian days this month (ALL=1 since 2010, FROM= TO=, FORCE=1, PROOF=1)
fetch-sa: ## Fetch missing or changed SA days this month (ALL=1 since 2010, FROM= TO=, FORCE=1, PROOF=1)
fetch-nsw fetch-vic fetch-sa: fetch-%:
	bin/run fetch-$*.rb $(if $(ALL),--all) $(if $(FORCE),--force) $(if $(PROOF),--proof) $(FROM) $(TO)
# fetch-act.rb always takes two dates, and skips the PDFs it already has. It has no --all, --force, --proof or --check.
fetch-act: ## Fetch the ACT days this month (FROM= TO=)
	bin/run fetch-act.rb $(or $(FROM),$(shell date +%Y-%m-01)) $(or $(TO),today)
check-nsw: ## List the NSW days since 2010 we don't have yet (or from FROM= to TO=, default today)
check-vic: ## List the Victorian days since 2010 we don't have yet (or from FROM= to TO=, default today)
check-sa: ## List the SA days since 2010 we don't have yet (or from FROM= to TO=, default today)
check-nsw check-vic check-sa: check-%:
	bin/run fetch-$*.rb --check $(if $(FROM),$(FROM) $(or $(TO),today),--all)

# For production and staging, as twfy's stateupdate loads into the database in its conf/general. Fetches, parses and
# loads the days missing from the database or changed since. With no dates, the newest 20 chamber days; with FROM or TO,
# every one in the range. Dates are YYYY-MM-DD, today or yesterday. DRY_RUN=1 only lists the days.
update-nsw: ## Fetch and load missing or changed NSW days (FROM= TO=, LIMIT=20 or 0 for no limit, DRY_RUN=1)
update-vic: ## Fetch and load missing or changed Victorian days (FROM= TO=, LIMIT=, DRY_RUN=1)
update-sa: ## Fetch and load missing or changed SA days (FROM= TO=, LIMIT=, DRY_RUN=1)
update-wa: ## Fetch and load missing or changed WA days (FROM= TO=, LIMIT=, DRY_RUN=1)
update-act: ## Fetch, parse and load missing or changed ACT days (FROM= TO=, LIMIT=, DRY_RUN=1)
update-nt: ## Fetch, parse and load missing or changed NT days (FROM= TO=, LIMIT=, DRY_RUN=1)
update-nsw update-vic update-sa update-wa update-act update-nt: update-%:
	STATE_BY_HAND=1 $(if $(FROM),STATE_FROM=$(FROM)) $(if $(TO),STATE_TO=$(TO)) $(if $(LIMIT),STATE_BACKFILL_LIMIT=$(LIMIT)) \
	  $(if $(DRY_RUN),DRY_RUN=1) ../twfy/scripts/stateupdate $*
