#include "CardAccess.h"
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/disk.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

int essa_receive_descriptor(int socket) {
    char byte;
    struct iovec payload = { &byte, 1 };
    union {
        struct cmsghdr header;
        char data[CMSG_SPACE(sizeof(int))];
    } control = {0};
    struct msghdr message = {
        .msg_iov = &payload,
        .msg_iovlen = 1,
        .msg_control = control.data,
        .msg_controllen = sizeof(control.data)
    };
    ssize_t n;
    do {
        n = recvmsg(socket, &message, 0);
    } while (n < 0 && errno == EINTR);
    if (n < 0) return -1;
    struct cmsghdr *c = CMSG_FIRSTHDR(&message);
    if (!c || c->cmsg_level != SOL_SOCKET || c->cmsg_type != SCM_RIGHTS ||
        c->cmsg_len != CMSG_LEN(sizeof(int))) return -1;
    int fd;
    memcpy(&fd, CMSG_DATA(c), sizeof(fd));
    if ((message.msg_flags & MSG_CTRUNC) || fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 ||
        (fcntl(fd, F_GETFL) & O_ACCMODE) != O_RDONLY) {
        close(fd);
        return -1;
    }
    return fd;
}

bool essa_card_matches(int fd, const char *path, uint64_t size) {
    struct stat opened, current;
    uint64_t blocks;
    uint32_t blockSize;
    return (fcntl(fd, F_GETFL) & O_ACCMODE) == O_RDONLY &&
           fstat(fd, &opened) == 0 && S_ISCHR(opened.st_mode) &&
           lstat(path, &current) == 0 && S_ISCHR(current.st_mode) &&
           current.st_rdev == opened.st_rdev &&
           ioctl(fd, DKIOCGETBLOCKSIZE, &blockSize) == 0 &&
           ioctl(fd, DKIOCGETBLOCKCOUNT, &blocks) == 0 &&
           blockSize >= 512 && blockSize <= 4096 && size % blockSize == 0 &&
           blocks == size / blockSize;
}
