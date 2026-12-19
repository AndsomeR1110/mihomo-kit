#!/bin/bash
exec /bin/bash "$(dirname "$0")/scripts/dns-override.sh" "$@"
