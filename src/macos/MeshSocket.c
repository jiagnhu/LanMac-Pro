// Loaded into easytier-core. It connects to its servers past a proxy's virtual network card, but not
// so the UDP sockets that find out the public address and open a direct way to another computer. Through
// the proxy they report the address of the proxy, or nothing, and everything goes by a public relay.
#include <sys/param.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <net/if.h>
#include <net/route.h>
#include <netinet/in.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>

// The network card of the default route, Wi-Fi or a cable, or 0. Asked every time, as it can change.
static unsigned real_card(int family) {
    int what[] = {CTL_NET, PF_ROUTE, 0, family, NET_RT_FLAGS, RTF_GATEWAY};
    size_t size = 0;
    if (sysctl(what, 6, NULL, &size, NULL, 0) || !size) return 0;
    size += size / 2; // Routes may come in between.
    char *all = malloc(size);
    if (!all) return 0;
    unsigned found = 0;
    if (!sysctl(what, 6, all, &size, NULL, 0)) {
        for (size_t at = 0; at + sizeof(struct rt_msghdr) <= size;) {
            const struct rt_msghdr *route = (const struct rt_msghdr *)(all + at);
            const struct sockaddr *to = (const struct sockaddr *)(route + 1);
            if (!route->rtm_msglen) break;
            at += route->rtm_msglen;
            char name[IF_NAMESIZE];
            int any = to->sa_family == AF_INET ? ((const struct sockaddr_in *)to)->sin_addr.s_addr == INADDR_ANY
                    : to->sa_family == AF_INET6 && IN6_IS_ADDR_UNSPECIFIED(&((const struct sockaddr_in6 *)to)->sin6_addr);
            if (!any || !(route->rtm_flags & RTF_UP) || !if_indextoname(route->rtm_index, name) || strncmp(name, "en", 2)) continue;
            int first = !(route->rtm_flags & RTF_IFSCOPE); // The one in use. The others only serve their own card.
            if (first || !found) found = route->rtm_index;
            if (first) break;
        }
    }
    free(all);
    return found;
}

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
