# Makefile для инструментов резервного копирования

CC = gcc
CFLAGS = -O3 -Wall -Wextra -pthread -march=native
LDFLAGS = -pthread

TOOLS_DIR = .
BIN_DIR = ../bin

# Исходные файлы
SOURCES = verify_checksum.c
TARGETS = $(BIN_DIR)/verify_checksum

.PHONY: all clean install

all: $(BIN_DIR) $(TARGETS)

$(BIN_DIR):
	mkdir -p $(BIN_DIR)

$(BIN_DIR)/verify_checksum: $(TOOLS_DIR)/verify_checksum.c
	$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS)

clean:
	rm -f $(TARGETS)

install: all
	install -m 755 $(BIN_DIR)/verify_checksum /usr/local/bin/

test: $(BIN_DIR)/verify_checksum
	@echo "Testing verify_checksum..."
	@echo "test" > /tmp/test_checksum.txt
	@$(BIN_DIR)/verify_checksum /tmp/test_checksum.txt
	@EXPECTED=$$(sha256sum /tmp/test_checksum.txt | awk '{print $$1}'); \
	RESULT=$$($(BIN_DIR)/verify_checksum /tmp/test_checksum.txt "$$EXPECTED"); \
	if [ "$$RESULT" = "MATCH" ]; then \
		echo "Test PASSED"; \
	else \
		echo "Test FAILED"; \
		exit 1; \
	fi
	@rm -f /tmp/test_checksum.txt
