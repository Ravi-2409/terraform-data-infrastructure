"""tfguard: offline static checks for this repository's Terraform code.

Terraform's own `validate` needs the CLI and provider downloads. tfguard needs
only Python: it parses every HCL file with python-hcl2 and enforces the
platform's conventions (security guard rails, tagging, pinning, wiring between
modules) and mirrors the Conftest plan policies in Python.
"""

__version__ = "1.0.0"
