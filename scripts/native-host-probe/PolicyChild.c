// Disposable fixture, compiled only by probe-native-ghostty-host.sh.
#include <locale.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <unistd.h>

static int marker(const char *path) {
    FILE *file = fopen(path, "w");
    if (!file) return 0;
    int ok = fputs("verified\n", file) >= 0;
    return fclose(file) == 0 && ok;
}

int main(int argc, char **argv) {
    struct sigaction action = {0};
    if (sigaction(SIGPIPE, NULL, &action) != 0 || action.sa_handler != SIG_DFL) {
        fputs("FAIL child inherited non-default SIGPIPE\n", stderr);
        return 2;
    }
    if (argc == 2 && strcmp(argv[1], "--broken-pipe") == 0) {
        int fds[2];
        if (pipe(fds) != 0) return 3;
        close(fds[0]);
        (void)write(fds[1], "x", 1);
        return 4;
    }
    const char *surface = getenv("CMUX_NATIVE_PROBE_SURFACE_ONLY");
    if (!surface || strcmp(surface, "surface-owned") != 0) {
        fputs("FAIL terminal surface environment missing\n", stderr);
        return 5;
    }
    const char *resources = getenv("GHOSTTY_RESOURCES_DIR");
    const char *expected = getenv("CMUX_NATIVE_PROBE_EXPECTED_RESOURCES");
    if (!resources || !expected || strcmp(resources, expected) != 0) {
        fputs("FAIL terminal resource identity mismatch\n", stderr);
        return 6;
    }
    if (!setlocale(LC_ALL, "")) {
        fputs("FAIL terminal child locale unavailable\n", stderr);
        return 7;
    }
    struct rlimit limit;
    if (getrlimit(RLIMIT_NOFILE, &limit) != 0) return 8;
    printf("CHILD SIGPIPE default; LC_NUMERIC=%s; RLIMIT_NOFILE=%llu/%llu\n",
           setlocale(LC_NUMERIC, NULL), (unsigned long long)limit.rlim_cur,
           (unsigned long long)limit.rlim_max);
    if (!marker(".probe-child-started")) return 9;
    puts("NATIVE_PROBE_READY");
    fflush(stdout);
    char input[128];
    if (!fgets(input, sizeof(input), stdin) || strcmp(input, "native-probe-input\n") != 0) return 10;
    if (!marker(".probe-child-replied")) return 11;
    puts("NATIVE_PROBE_REPLY_OK");
    fflush(stdout);
    return 0;
}
