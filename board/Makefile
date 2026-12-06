PYTHON ?= python3

.PHONY: lint test board

lint:
	$(PYTHON) -m py_compile project.py render.py
	$(PYTHON) -m py_compile tests/test_project.py tests/test_render.py

test:
	$(PYTHON) -m unittest discover -s tests -v

board:
	$(PYTHON) render.py --root .. --out out
