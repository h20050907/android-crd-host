#include <arpa/inet.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

#define OUT_W 360
#define OUT_H 800
#define OUT_BYTES (OUT_W * OUT_H * 4)

static int read_exact(int fd, void *buf, size_t n) {
    uint8_t *p = (uint8_t *)buf;
    size_t got = 0;
    while (got < n) {
        ssize_t r = read(fd, p + got, n - got);
        if (r < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (r == 0) return -1;
        got += (size_t)r;
    }
    return 0;
}

static int write_exact(int fd, const void *buf, size_t n) {
    const uint8_t *p = (const uint8_t *)buf;
    size_t sent = 0;
    while (sent < n) {
        ssize_t w = send(fd, p + sent, n - sent, MSG_NOSIGNAL);
        if (w < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        sent += (size_t)w;
    }
    return 0;
}

static int capture_screencap(uint8_t *raw_buf, size_t raw_cap, uint32_t *out_w, uint32_t *out_h) {
    int pfd[2];
    if (pipe(pfd) != 0) return -1;

    pid_t pid = fork();
    if (pid < 0) {
        close(pfd[0]);
        close(pfd[1]);
        return -1;
    }
    if (pid == 0) {
        close(pfd[0]);
        dup2(pfd[1], STDOUT_FILENO);
        close(pfd[1]);
        char *argv[] = {"/system/bin/screencap", NULL};
        execv("/system/bin/screencap", argv);
        _exit(127);
    }

    close(pfd[1]);
    uint32_t hdr[4];
    int ok = 0;
    if (read_exact(pfd[0], hdr, sizeof(hdr)) == 0) {
        uint32_t w = hdr[0];
        uint32_t h = hdr[1];
        size_t need = (size_t)w * (size_t)h * 4;
        if (w > 0 && h > 0 && need <= raw_cap) {
            if (read_exact(pfd[0], raw_buf, need) == 0) {
                *out_w = w;
                *out_h = h;
                ok = 1;
            }
        }
    }
    close(pfd[0]);
    int st = 0;
    waitpid(pid, &st, 0);
    return ok ? 0 : -1;
}

static void downsample_to_bgr0(const uint8_t *src, uint32_t sw, uint32_t sh, uint8_t *dst) {
    if (sw == 1080 && sh == 2400) {
        for (int y = 0; y < OUT_H; y++) {
            const uint8_t *row = src + ((size_t)(y * 3) * sw) * 4;
            uint8_t *out = dst + ((size_t)y * OUT_W) * 4;
            for (int x = 0; x < OUT_W; x++) {
                const uint8_t *px = row + (x * 3) * 4;
                out[0] = px[2]; // B
                out[1] = px[1]; // G
                out[2] = px[0]; // R
                out[3] = 0xFF;
                out += 4;
            }
        }
        return;
    }

    // Generic nearest-neighbor aspect-preserving fit into 360x800
    memset(dst, 0, OUT_BYTES);
    double scale_x = (double)OUT_W / (double)sw;
    double scale_y = (double)OUT_H / (double)sh;
    double scale = scale_x < scale_y ? scale_x : scale_y;
    int draw_w = (int)(sw * scale);
    int draw_h = (int)(sh * scale);
    int off_x = (OUT_W - draw_w) / 2;
    int off_y = (OUT_H - draw_h) / 2;
    for (int y = 0; y < draw_h; y++) {
        uint32_t sy = (uint32_t)((double)y / scale);
        if (sy >= sh) sy = sh - 1;
        const uint8_t *row = src + ((size_t)sy * sw) * 4;
        uint8_t *out = dst + ((size_t)(y + off_y) * OUT_W + off_x) * 4;
        for (int x = 0; x < draw_w; x++) {
            uint32_t sx = (uint32_t)((double)x / scale);
            if (sx >= sw) sx = sw - 1;
            const uint8_t *px = row + sx * 4;
            out[0] = px[2];
            out[1] = px[1];
            out[2] = px[0];
            out[3] = 0xFF;
            out += 4;
        }
    }
}

int main(void) {
    signal(SIGPIPE, SIG_IGN);

    size_t raw_cap = 2400 * 2400 * 4;
    uint8_t *raw_buf = (uint8_t *)malloc(raw_cap);
    uint8_t *out_buf = (uint8_t *)malloc(OUT_BYTES);
    uint8_t *prev_buf = (uint8_t *)malloc(OUT_BYTES);
    if (!raw_buf || !out_buf || !prev_buf) {
        fprintf(stderr, "malloc failed\n");
        return 1;
    }

    int srv = socket(AF_UNIX, SOCK_STREAM, 0);
    if (srv < 0) {
        perror("socket");
        return 1;
    }

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    const char name[] = "\0mix4_fb";
    memcpy(addr.sun_path, name, sizeof(name) - 1);
    socklen_t addrlen = (socklen_t)(offsetof(struct sockaddr_un, sun_path) + sizeof(name) - 1);

    if (bind(srv, (struct sockaddr *)&addr, addrlen) < 0) {
        perror("bind");
        return 1;
    }
    if (listen(srv, 4) < 0) {
        perror("listen");
        return 1;
    }

    fprintf(stderr, "root_fb_server listening on @mix4_fb\n");
    fflush(stderr);

    for (;;) {
        int cli = accept(srv, NULL, NULL);
        if (cli < 0) {
            if (errno == EINTR) continue;
            break;
        }
        fprintf(stderr, "client connected\n");
        fflush(stderr);

        int has_prev = 0;
        for (;;) {
            uint32_t sw = 0, sh = 0;
            if (capture_screencap(raw_buf, raw_cap, &sw, &sh) == 0) {
                downsample_to_bgr0(raw_buf, sw, sh, out_buf);
                if (!has_prev || memcmp(out_buf, prev_buf, OUT_BYTES) != 0) {
                    if (write_exact(cli, out_buf, OUT_BYTES) != 0) {
                        break;
                    }
                    memcpy(prev_buf, out_buf, OUT_BYTES);
                    has_prev = 1;
                }
            }
            usleep(30000);
        }

        fprintf(stderr, "client disconnected\n");
        fflush(stderr);
        close(cli);
    }

    return 0;
}
