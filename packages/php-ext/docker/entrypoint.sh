#!/bin/sh
set -e
case "${1:-}" in
    '' | *.json)
        exec php /rojson/docker/demo.php "$@"
        ;;
    tests)
        php -v | head -n 1
        php -d memory_limit=1G /rojson/packages/php/tests/run.php
        php /rojson/packages/php-ext/tests/hostile.php
        exec php /rojson/packages/php-ext/tests/compare.php "${2:-1}" 500
        ;;
    *)
        exec "$@"
        ;;
esac
