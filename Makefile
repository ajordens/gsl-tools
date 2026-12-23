.PHONY: test install

test:
	bash tests/gsl-tidy.test.sh
	bash tests/gsl-commit-msg-hook.test.sh

install:
	./setup.sh
