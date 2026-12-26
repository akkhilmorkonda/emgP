# Native build and tests of lib/sigproc: `make` (or `make test`).
CC      ?= gcc
CFLAGS  := -std=c99 -O2 -g -Wall -Wextra -Werror -Wdouble-promotion \
           -Wfloat-conversion
LIBDIR  := ../../lib/sigproc
BUILD   ?= build
SRCS    := $(wildcard $(LIBDIR)/*.c) test_sigproc.c
HDRS    := $(wildcard $(LIBDIR)/*.h)

.PHONY: test clean
test: $(BUILD)/test_sigproc
	$(BUILD)/test_sigproc

$(BUILD)/test_sigproc: $(SRCS) $(HDRS) Makefile
	@mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -I$(LIBDIR) -o $@ $(SRCS) -lm

clean:
	rm -rf $(BUILD)
