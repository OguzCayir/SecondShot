#ifndef FDPASS_H
#define FDPASS_H

// Receives one file descriptor sent over a unix socket (SCM_RIGHTS).
// Returns the descriptor, or -1. The CMSG macros don't exist in Swift so this bit is C.
int receive_fd(int sock);

#endif
