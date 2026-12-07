#  Rujitsu -- build, proof, and example entry points.
#
#  The toolchain is located via PATH or D800_GNAT_ROOT:
#    1. gprbuild and gnatprove from PATH, when both are already available;
#    2. otherwise D800_GNAT_ROOT (default ~/Library/Caches/d800-toolchains/16.1.0-1)
#       with the GNATprove/SPARK and GNAT bin directories prepended.
#
#  Useful variables:
#    D800_GNAT_ROOT  root of the local GNAT/GNATprove installation
#    PREFIX          installation prefix for "make install" (default /usr/local)
#    DESTDIR         staging directory for "make install"

RUJITSU_DIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
GPR         := $(RUJITSU_DIR)/rujitsu.gpr
CLI         := $(RUJITSU_DIR)/bin/rjt
EXAMPLES    := $(RUJITSU_DIR)/examples
EXAMPLE_OUT := $(EXAMPLES)/build

GNAT_ROOT ?= $(if $(D800_GNAT_ROOT),$(D800_GNAT_ROOT),$(HOME)/Library/Caches/d800-toolchains/16.1.0-1)

empty :=
space := $(empty) $(empty)
TOOLCHAIN_DIRS := $(wildcard \
    $(GNAT_ROOT)/gnatprove/libexec/spark/bin \
    $(GNAT_ROOT)/gnatprove/*/libexec/spark/bin \
    $(GNAT_ROOT)/gnatprove/bin \
    $(GNAT_ROOT)/gnatprove/*/bin \
    $(GNAT_ROOT)/gnat/bin \
    $(GNAT_ROOT)/gnat/*/bin)
TOOLCHAIN_PATH := $(subst $(space),:,$(strip $(TOOLCHAIN_DIRS)))

TOOLCHAIN_READY := $(shell command -v gprbuild >/dev/null 2>&1 && command -v gnatprove >/dev/null 2>&1 && echo yes)
ifeq ($(TOOLCHAIN_READY),)
  ifneq ($(TOOLCHAIN_PATH),)
    export PATH := $(TOOLCHAIN_PATH):$(PATH)
  endif
endif

PROVE_FLAGS := -j0 --mode=all --proof=per_check --prover=cvc5,z3 --timeout=15 \
               --report=fail --checks-as-errors=on
EXAMPLE_PROVE_FLAGS := --mode=all --level=2 --checks-as-errors=on

PREFIX ?= /usr/local
DESTDIR ?=

.PHONY: all build test prove examples install clean help

all: build

help:
	@echo "Rujitsu targets:"
	@echo "  make build     compile rjt (rujitsu) and the host self-tests"
	@echo "  make test      run the ISA, optimizer, and codegen self-tests"
	@echo "  make prove     prove the whole compiler with GNATprove"
	@echo "  make examples  prove and compile the three Mini-SPARK examples"
	@echo "  make install   install rjt and rujitsu symlink under \$$PREFIX/bin"
	@echo "  make clean     remove build products"
	@echo ""
	@echo "GNAT root: $(GNAT_ROOT)"

build:
	@command -v gprbuild >/dev/null 2>&1 || { \
	  echo "error: gprbuild not found. Set D800_GNAT_ROOT or add it to PATH." >&2; \
	  exit 1; \
	}
	gprbuild -P "$(GPR)" -p
	ln -sf rjt "$(RUJITSU_DIR)/bin/rujitsu"
	ln -sf rjt "$(RUJITSU_DIR)/bin/rujitsu_cli"

test: build
	"$(RUJITSU_DIR)/bin/rujitsu_isa_selftest"
	"$(RUJITSU_DIR)/bin/rujitsu_opt_selftest"
	@tmp=$$(mktemp -d) && trap 'rm -rf "$$tmp"' EXIT && \
	  "$(RUJITSU_DIR)/bin/rujitsu_codegen_selftest" "$$tmp"

prove:
	@command -v gnatprove >/dev/null 2>&1 || { \
	  echo "error: gnatprove not found. Set D800_GNAT_ROOT or add it to PATH." >&2; \
	  exit 1; \
	}
	gnatprove -P "$(GPR)" $(PROVE_FLAGS) \
	  -u rujitsu_types.ads rujitsu_code_buf.adb rujitsu_image.adb rujitsu_obj.adb \
	     rujitsu_tx19a_isa.adb rujitsu_fr80_isa.adb \
	     rujitsu_ir.ads rujitsu_ir_verify.adb rujitsu_ir_interp.adb rujitsu_ir_opt.adb \
	     rujitsu_tx19a_codegen.adb rujitsu_fr80_codegen.adb
	gnatprove -P "$(GPR)" $(PROVE_FLAGS) \
	  -u rujitsu_front_lex.adb rujitsu_front_state.adb rujitsu_front_lower.adb

examples: build
	@set -e; \
	for project in \
	    "$(EXAMPLES)/01_hello_tx19a/hello_tx.gpr" \
	    "$(EXAMPLES)/02_dual_core_crc/dual_core_crc.gpr" \
	    "$(EXAMPLES)/03_mmio_sensor_fr80/sensor_poll.gpr"; do \
	  echo "==> gnatprove $$project"; \
	  gnatprove -P "$$project" $(EXAMPLE_PROVE_FLAGS); \
	done
	@mkdir -p "$(EXAMPLE_OUT)/bin" "$(EXAMPLE_OUT)/obj"
	@echo "==> compile 01_hello_tx19a for generic-tx19a"
	"$(CLI)" --profile generic-tx19a --base 0x10000 --entry RUN \
	  --spec "$(EXAMPLES)/01_hello_tx19a/hello_tx.ads" \
	  --body "$(EXAMPLES)/01_hello_tx19a/hello_tx.adb" \
	  --map "$(EXAMPLE_OUT)/bin/hello_tx19a.map" \
	  --out "$(EXAMPLE_OUT)/bin/hello_tx19a.bin"
	@set -e; \
	for profile in generic-tx19a generic-fr80; do \
	  suffix=$${profile#generic-}; \
	  echo "==> compile 02_dual_core_crc for $$profile (separate objects)"; \
	  "$(CLI)" --profile "$$profile" \
	    --emit-obj "$(EXAMPLE_OUT)/obj/crc_math_$$suffix.rjobj" \
	    --spec "$(EXAMPLES)/02_dual_core_crc/crc_math.ads" \
	    --body "$(EXAMPLES)/02_dual_core_crc/crc_math.adb"; \
	  "$(CLI)" --profile "$$profile" \
	    --emit-obj "$(EXAMPLE_OUT)/obj/crc_app_$$suffix.rjobj" \
	    --spec "$(EXAMPLES)/02_dual_core_crc/crc_math.ads" \
	    --spec "$(EXAMPLES)/02_dual_core_crc/crc_app.ads" \
	    --body "$(EXAMPLES)/02_dual_core_crc/crc_app.adb"; \
	  "$(CLI)" --profile "$$profile" \
	    --link "$(EXAMPLE_OUT)/obj/crc_math_$$suffix.rjobj" \
	    --link "$(EXAMPLE_OUT)/obj/crc_app_$$suffix.rjobj" \
	    --base 0x10000 --entry RUN \
	    --map "$(EXAMPLE_OUT)/bin/dual_core_crc_$$suffix.map" \
	    --out "$(EXAMPLE_OUT)/bin/dual_core_crc_$$suffix.bin"; \
	done
	@echo "==> compile 03_mmio_sensor_fr80 for generic-fr80"
	"$(CLI)" --profile generic-fr80 --base 0x10000 --entry RUN \
	  --spec "$(EXAMPLES)/03_mmio_sensor_fr80/sensor_poll.ads" \
	  --body "$(EXAMPLES)/03_mmio_sensor_fr80/sensor_poll.adb" \
	  --map "$(EXAMPLE_OUT)/bin/sensor_poll_fr80.map" \
	  --out "$(EXAMPLE_OUT)/bin/sensor_poll_fr80.bin"
	@echo "Examples built:"
	@ls -l "$(EXAMPLE_OUT)/bin"

install: build
	install -d "$(DESTDIR)$(PREFIX)/bin"
	install -m 755 "$(CLI)" "$(DESTDIR)$(PREFIX)/bin/rjt"
	ln -sf rjt "$(DESTDIR)$(PREFIX)/bin/rujitsu"

clean:
	rm -rf "$(RUJITSU_DIR)/obj" "$(RUJITSU_DIR)/bin" "$(EXAMPLE_OUT)"
	rm -rf "$(EXAMPLES)"/*/obj "$(EXAMPLES)"/*/bin
