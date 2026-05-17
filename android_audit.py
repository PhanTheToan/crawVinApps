#!/usr/bin/env python3
"""Compatibility wrapper for the android_audit package CLI."""

from android_audit.cli import main
import sys

if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
