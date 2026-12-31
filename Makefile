.PHONY: test install

test:
	bash tests/gsl-tidy.test.sh
	node --test tests/gsl-tidy-orca.test.mjs
	bash tests/gsl-commit-msg-hook.test.sh

install:
	./setup.sh
