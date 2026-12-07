PYTHON ?= python3

.PHONY: lint test board view

lint:
	$(PYTHON) -m py_compile project.py render.py ingest.py adapters/witness.py
	$(PYTHON) -m py_compile tests/test_project.py tests/test_render.py tests/test_witness.py tests/test_ingest.py

test:
	$(PYTHON) -m unittest discover -s tests -v

board:
	$(PYTHON) render.py --root .. --out app

view:
	cd app && ./run.sh
