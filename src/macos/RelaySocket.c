// Opens the connection to a relay server for ssh and hands it over (ProxyUseFdpass), so ssh itself talks
// to the server. A proxy's virtual network card cuts SSH off or takes a detour, so use the real one.
// The words on stderr are for relayReason in OwnRelay.swift.
#include "RealCard.h"
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <stdio.h>
#include <unistd.h>

static int is_loopback(const struct sockaddr *to) {
    if (to->sa_family == AF_INET6) return IN6_IS_ADDR_LOOPBACK(&((const struct sockaddr_in6 *)to)->sin6_addr);
    return ntohl(((const struct sockaddr_in *)to)->sin_addr.s_addr) >> 24 == 127;
}
// Proxies answer the question for a name with one of these. Past the proxy it leads nowhere.
static int is_made_up(const struct sockaddr *to) {
    return to->sa_family == AF_INET && ntohl(((const struct sockaddr_in *)to)->sin_addr.s_addr) >> 17 == (198u << 24 | 18u << 16) >> 17;
}

static int open_to(const struct addrinfo *to) {
    int fd = socket(to->ai_family, SOCK_STREAM, 0), on = 1, error = 0;
    if (fd < 0) return -1;
    if (!is_loopback(to->ai_addr)) {
        int six = to->ai_family == AF_INET6;
        unsigned card = real_card(to->ai_family);
        if (card) setsockopt(fd, six ? IPPROTO_IPV6 : IPPROTO_IP, six ? IPV6_BOUND_IF : IP_BOUND_IF, &card, sizeof card);
    }
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, sizeof on);
    int flags = fcntl(fd, F_GETFL);
    fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    if (connect(fd, to->ai_addr, to->ai_addrlen)) {
        struct pollfd wait = {fd, POLLOUT, 0};
        socklen_t size = sizeof error;
        if (errno != EINPROGRESS) error = errno;
        else if (poll(&wait, 1, 8000) != 1) error = ETIMEDOUT;
        else getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size);
    }
    if (error) { close(fd); errno = error; return -1; }
    fcntl(fd, F_SETFL, flags);
    return fd;
}

int main(int count, char **args) {
    if (count != 3) return 2;
    struct addrinfo want = {.ai_socktype = SOCK_STREAM}, *all = NULL;
    if (getaddrinfo(args[1], args[2], &want, &all)) { fputs("lanmac: unknown name\n", stderr); return 1; }
    int fd = -1, made_up = 0;
    for (const struct addrinfo *to = all; to && fd < 0; to = to->ai_next) {
        if (is_made_up(to->ai_addr)) { made_up = 1; continue; }
        fd = open_to(to);
    }
    if (fd < 0) { fputs(made_up ? "lanmac: made-up address\n" : errno == ECONNREFUSED ? "lanmac: refused\n" : "lanmac: no answer\n", stderr); return 1; }
    char byte = 0;
    union { struct cmsghdr header; char space[CMSG_SPACE(sizeof(int))]; } control = {0};
    struct iovec data = {&byte, 1};
    struct msghdr message = {.msg_iov = &data, .msg_iovlen = 1, .msg_control = control.space, .msg_controllen = sizeof control.space};
    struct cmsghdr *header = CMSG_FIRSTHDR(&message);
    header->cmsg_level = SOL_SOCKET; header->cmsg_type = SCM_RIGHTS; header->cmsg_len = CMSG_LEN(sizeof(int));
    memcpy(CMSG_DATA(header), &fd, sizeof fd);
    return sendmsg(STDOUT_FILENO, &message, 0) == 1 ? 0 : 1;
}
