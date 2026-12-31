PHP_ARG_ENABLE([rojson],
  [whether to enable the ROJSON extension],
  [AS_HELP_STRING([--enable-rojson], [Enable the ROJSON extension])],
  [yes])

if test "$PHP_ROJSON" != "no"; then
  AC_PATH_PROG([CARGO], [cargo], [no])
  AC_ARG_VAR([ROJSON_CORE], [prebuilt librojson_php.a, so that Rust is not needed])
  if test -z "$ROJSON_CORE" && test "$CARGO" = "no"; then
    AC_MSG_ERROR([cargo not found. Install Rust 1.82 or later, or set ROJSON_CORE=/path/to/librojson_php.a])
  fi
  PHP_NEW_EXTENSION([rojson], [rojson.c encode.c decode.c], [$ext_shared],, [-Wall -Wextra -Wno-unused-parameter -Wno-sign-compare -fvisibility=hidden])
  if test -z "$ROJSON_CORE"; then
    ROJSON_CORE="$abs_builddir/core/target/release/librojson_php.a"
    PHP_ADD_MAKEFILE_FRAGMENT
  fi
  PHP_ADD_EXTENSION_DEP([rojson], [json])
  PHP_ADD_EXTENSION_DEP([rojson], [spl])

  ROJSON_SHARED_LIBADD="-Wl,--exclude-libs,ALL -Wl,$ROJSON_CORE -lpthread -ldl -lm"
  ROJSON_SHARED_DEPENDENCIES="$ROJSON_CORE"
  PHP_SUBST([CARGO])
  PHP_SUBST([ROJSON_CORE])
  PHP_SUBST([ROJSON_SHARED_LIBADD])
  PHP_SUBST([ROJSON_SHARED_DEPENDENCIES])
fi
