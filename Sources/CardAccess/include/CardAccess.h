#pragma once

#include <stdbool.h>
#include <stdint.h>

// Darwin's CMSG_* and disk ioctl macros are not imported by Swift.
int essa_receive_descriptor(int socket);
bool essa_card_matches(int fd, const char *path, uint64_t size);
