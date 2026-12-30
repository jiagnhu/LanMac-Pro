// Loaded into easytier-core. It connects to its servers past a proxy's virtual network card, but not
// so the UDP sockets that find out the public address and open a direct way to another computer. Through
// the proxy they report the address of the proxy, or nothing, and everything goes by a public relay.
#include "RealCard.h"
#include <errno.h>

static int bind_past_proxy(int fd, const struct sockaddr *to, socklen_t length) {
    int before = errno, type = 0;
    socklen_t size = sizeof type;
    if (to && !getsockopt(fd, SOL_SOCKET, SO_TYPE, &type, &size) && type == SOCK_DGRAM) {
        int six = to->sa_family == AF_INET6;
        if (six ? length >= sizeof(struct sockaddr_in6) && IN6_IS_ADDR_UNSPECIFIED(&((const struct sockaddr_in6 *)to)->sin6_addr)
                : to->sa_family == AF_INET && ((const struct sockaddr_in *)to)->sin_addr.s_addr == INADDR_ANY) {
            unsigned card = real_card(to->sa_family);
            if (card) setsockopt(fd, six ? IPPROTO_IPV6 : IPPROTO_IP, six ? IPV6_BOUND_IF : IP_BOUND_IF, &card, sizeof card);
        }
    }
    errno = before;
    return bind(fd, to, length);
}

__attribute__((used, section("__DATA,__interpose"))) static const struct { const void *new, *old; } hooks[] = {
    {(const void *)bind_past_proxy, (const void *)bind}
};
