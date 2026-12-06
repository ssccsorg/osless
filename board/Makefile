PYTHON ?= python3

.PHONY: lint test

lint:
	$(PYTHON) -m py_compile project.py
	$(PYTHON) -m py_compile tests/test_project.py

test:
	$(PYTHON) -m unittest discover -s tests -v
