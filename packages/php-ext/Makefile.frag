$(ROJSON_CORE): $(srcdir)/core/Cargo.toml $(srcdir)/core/src/lib.rs $(wildcard $(srcdir)/../rust/src/*.rs)
	$(CARGO) build --release --manifest-path $(srcdir)/core/Cargo.toml --target-dir $(builddir)/core/target
	@touch $@
