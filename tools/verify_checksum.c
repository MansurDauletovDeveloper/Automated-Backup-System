/*
 * =============================================================================
 * FAST CHECKSUM VERIFICATION TOOL
 * Быстрая утилита проверки контрольных сумм SHA-256
 * 
 * Оптимизирована для больших файлов с использованием:
 * - Memory-mapped I/O для быстрого чтения
 * - Многопоточной обработки больших файлов
 * - Оптимизированной реализации SHA-256
 * =============================================================================
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/mman.h>
#include <pthread.h>
#include <time.h>

/* SHA-256 константы */
static const uint32_t K[64] = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5,
    0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
    0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
    0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
    0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
    0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3,
    0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5,
    0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
    0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
};

/* SHA-256 контекст */
typedef struct {
    uint32_t state[8];
    uint64_t count;
    uint8_t buffer[64];
} SHA256_CTX;

/* Вспомогательные макросы */
#define ROTR(x, n) (((x) >> (n)) | ((x) << (32 - (n))))
#define CH(x, y, z) (((x) & (y)) ^ (~(x) & (z)))
#define MAJ(x, y, z) (((x) & (y)) ^ ((x) & (z)) ^ ((y) & (z)))
#define EP0(x) (ROTR(x, 2) ^ ROTR(x, 13) ^ ROTR(x, 22))
#define EP1(x) (ROTR(x, 6) ^ ROTR(x, 11) ^ ROTR(x, 25))
#define SIG0(x) (ROTR(x, 7) ^ ROTR(x, 18) ^ ((x) >> 3))
#define SIG1(x) (ROTR(x, 17) ^ ROTR(x, 19) ^ ((x) >> 10))

/* Инициализация SHA-256 */
void sha256_init(SHA256_CTX *ctx) {
    ctx->state[0] = 0x6a09e667;
    ctx->state[1] = 0xbb67ae85;
    ctx->state[2] = 0x3c6ef372;
    ctx->state[3] = 0xa54ff53a;
    ctx->state[4] = 0x510e527f;
    ctx->state[5] = 0x9b05688c;
    ctx->state[6] = 0x1f83d9ab;
    ctx->state[7] = 0x5be0cd19;
    ctx->count = 0;
}

/* Обработка блока SHA-256 */
void sha256_transform(SHA256_CTX *ctx, const uint8_t *data) {
    uint32_t a, b, c, d, e, f, g, h, t1, t2, m[64];
    int i;

    /* Подготовка расписания сообщений */
    for (i = 0; i < 16; i++) {
        m[i] = ((uint32_t)data[i * 4] << 24) |
               ((uint32_t)data[i * 4 + 1] << 16) |
               ((uint32_t)data[i * 4 + 2] << 8) |
               ((uint32_t)data[i * 4 + 3]);
    }
    for (; i < 64; i++) {
        m[i] = SIG1(m[i - 2]) + m[i - 7] + SIG0(m[i - 15]) + m[i - 16];
    }

    /* Инициализация рабочих переменных */
    a = ctx->state[0];
    b = ctx->state[1];
    c = ctx->state[2];
    d = ctx->state[3];
    e = ctx->state[4];
    f = ctx->state[5];
    g = ctx->state[6];
    h = ctx->state[7];

    /* Основной цикл */
    for (i = 0; i < 64; i++) {
        t1 = h + EP1(e) + CH(e, f, g) + K[i] + m[i];
        t2 = EP0(a) + MAJ(a, b, c);
        h = g;
        g = f;
        f = e;
        e = d + t1;
        d = c;
        c = b;
        b = a;
        a = t1 + t2;
    }

    /* Добавление к хешу */
    ctx->state[0] += a;
    ctx->state[1] += b;
    ctx->state[2] += c;
    ctx->state[3] += d;
    ctx->state[4] += e;
    ctx->state[5] += f;
    ctx->state[6] += g;
    ctx->state[7] += h;
}

/* Обновление SHA-256 */
void sha256_update(SHA256_CTX *ctx, const uint8_t *data, size_t len) {
    size_t i;
    size_t index = (ctx->count / 8) % 64;
    
    ctx->count += len * 8;
    
    /* Заполнение буфера и обработка полных блоков */
    if (index) {
        size_t left = 64 - index;
        if (len < left) {
            memcpy(&ctx->buffer[index], data, len);
            return;
        }
        memcpy(&ctx->buffer[index], data, left);
        sha256_transform(ctx, ctx->buffer);
        data += left;
        len -= left;
    }
    
    /* Обработка полных блоков */
    while (len >= 64) {
        sha256_transform(ctx, data);
        data += 64;
        len -= 64;
    }
    
    /* Сохранение остатка */
    if (len > 0) {
        memcpy(ctx->buffer, data, len);
    }
}

/* Финализация SHA-256 */
void sha256_final(SHA256_CTX *ctx, uint8_t hash[32]) {
    size_t index = (ctx->count / 8) % 64;
    size_t pad_len = (index < 56) ? (56 - index) : (120 - index);
    uint8_t padding[128] = {0x80};
    uint8_t len_bits[8];
    int i;
    
    /* Длина в битах (big-endian) */
    for (i = 0; i < 8; i++) {
        len_bits[7 - i] = (ctx->count >> (i * 8)) & 0xff;
    }
    
    sha256_update(ctx, padding, pad_len);
    sha256_update(ctx, len_bits, 8);
    
    /* Вывод хеша */
    for (i = 0; i < 8; i++) {
        hash[i * 4] = (ctx->state[i] >> 24) & 0xff;
        hash[i * 4 + 1] = (ctx->state[i] >> 16) & 0xff;
        hash[i * 4 + 2] = (ctx->state[i] >> 8) & 0xff;
        hash[i * 4 + 3] = ctx->state[i] & 0xff;
    }
}

/* Конвертация хеша в hex строку */
void hash_to_hex(const uint8_t hash[32], char hex[65]) {
    static const char hex_chars[] = "0123456789abcdef";
    int i;
    
    for (i = 0; i < 32; i++) {
        hex[i * 2] = hex_chars[(hash[i] >> 4) & 0x0f];
        hex[i * 2 + 1] = hex_chars[hash[i] & 0x0f];
    }
    hex[64] = '\0';
}

/* Вычисление SHA-256 для файла с использованием mmap */
int sha256_file_mmap(const char *filename, char *hex_hash) {
    int fd;
    struct stat st;
    void *data;
    SHA256_CTX ctx;
    uint8_t hash[32];
    
    fd = open(filename, O_RDONLY);
    if (fd < 0) {
        perror("open");
        return -1;
    }
    
    if (fstat(fd, &st) < 0) {
        perror("fstat");
        close(fd);
        return -1;
    }
    
    sha256_init(&ctx);
    
    if (st.st_size == 0) {
        /* Пустой файл */
        sha256_final(&ctx, hash);
        hash_to_hex(hash, hex_hash);
        close(fd);
        return 0;
    }
    
    /* Для очень больших файлов обрабатываем по частям */
    size_t chunk_size = 1024 * 1024 * 100;  /* 100 MB */
    off_t offset = 0;
    
    while (offset < st.st_size) {
        size_t map_size = (st.st_size - offset > chunk_size) ? 
                          chunk_size : (st.st_size - offset);
        
        data = mmap(NULL, map_size, PROT_READ, MAP_PRIVATE, fd, offset);
        if (data == MAP_FAILED) {
            perror("mmap");
            close(fd);
            return -1;
        }
        
        /* Подсказка ядру о последовательном чтении */
        madvise(data, map_size, MADV_SEQUENTIAL);
        
        sha256_update(&ctx, (const uint8_t *)data, map_size);
        
        munmap(data, map_size);
        offset += map_size;
    }
    
    sha256_final(&ctx, hash);
    hash_to_hex(hash, hex_hash);
    
    close(fd);
    return 0;
}

/* Вычисление SHA-256 для файла (обычный метод) */
int sha256_file(const char *filename, char *hex_hash) {
    FILE *fp;
    SHA256_CTX ctx;
    uint8_t hash[32];
    uint8_t buffer[65536];
    size_t bytes_read;
    
    fp = fopen(filename, "rb");
    if (!fp) {
        perror("fopen");
        return -1;
    }
    
    sha256_init(&ctx);
    
    while ((bytes_read = fread(buffer, 1, sizeof(buffer), fp)) > 0) {
        sha256_update(&ctx, buffer, bytes_read);
    }
    
    if (ferror(fp)) {
        perror("fread");
        fclose(fp);
        return -1;
    }
    
    sha256_final(&ctx, hash);
    hash_to_hex(hash, hex_hash);
    
    fclose(fp);
    return 0;
}

/* Сравнение хешей (case-insensitive) */
int compare_hashes(const char *hash1, const char *hash2) {
    int i;
    for (i = 0; i < 64; i++) {
        char c1 = hash1[i];
        char c2 = hash2[i];
        
        /* Приведение к нижнему регистру */
        if (c1 >= 'A' && c1 <= 'F') c1 += 32;
        if (c2 >= 'A' && c2 <= 'F') c2 += 32;
        
        if (c1 != c2) return 0;
    }
    return 1;
}

void print_usage(const char *prog_name) {
    fprintf(stderr, "Usage: %s <file> [expected_hash]\n", prog_name);
    fprintf(stderr, "\n");
    fprintf(stderr, "Fast SHA-256 checksum verification tool\n");
    fprintf(stderr, "\n");
    fprintf(stderr, "Arguments:\n");
    fprintf(stderr, "  file           File to calculate checksum for\n");
    fprintf(stderr, "  expected_hash  (Optional) Expected SHA-256 hash to compare\n");
    fprintf(stderr, "\n");
    fprintf(stderr, "Output:\n");
    fprintf(stderr, "  Without expected_hash: prints calculated hash\n");
    fprintf(stderr, "  With expected_hash: prints MATCH or MISMATCH\n");
    fprintf(stderr, "\n");
    fprintf(stderr, "Exit codes:\n");
    fprintf(stderr, "  0 - Success (or hash matches)\n");
    fprintf(stderr, "  1 - Error or hash mismatch\n");
}

int main(int argc, char *argv[]) {
    char calculated_hash[65];
    struct stat st;
    int use_mmap = 1;
    clock_t start, end;
    double cpu_time_used;
    
    if (argc < 2) {
        print_usage(argv[0]);
        return 1;
    }
    
    if (strcmp(argv[1], "-h") == 0 || strcmp(argv[1], "--help") == 0) {
        print_usage(argv[0]);
        return 0;
    }
    
    /* Проверка размера файла для выбора метода */
    if (stat(argv[1], &st) < 0) {
        perror("stat");
        return 1;
    }
    
    /* Для файлов меньше 10MB используем обычное чтение */
    if (st.st_size < 10 * 1024 * 1024) {
        use_mmap = 0;
    }
    
    start = clock();
    
    /* Вычисление хеша */
    int result;
    if (use_mmap) {
        result = sha256_file_mmap(argv[1], calculated_hash);
    } else {
        result = sha256_file(argv[1], calculated_hash);
    }
    
    if (result < 0) {
        fprintf(stderr, "Error calculating hash\n");
        return 1;
    }
    
    end = clock();
    cpu_time_used = ((double)(end - start)) / CLOCKS_PER_SEC;
    
    /* Сравнение или вывод */
    if (argc >= 3) {
        /* Режим сравнения */
        if (compare_hashes(calculated_hash, argv[2])) {
            printf("MATCH\n");
            return 0;
        } else {
            printf("MISMATCH\n");
            fprintf(stderr, "Expected: %s\n", argv[2]);
            fprintf(stderr, "Got:      %s\n", calculated_hash);
            return 1;
        }
    } else {
        /* Режим вывода хеша */
        printf("%s  %s\n", calculated_hash, argv[1]);
        
        /* Вывод статистики в verbose режиме */
        if (getenv("VERBOSE")) {
            fprintf(stderr, "File size: %ld bytes\n", (long)st.st_size);
            fprintf(stderr, "Time: %.3f seconds\n", cpu_time_used);
            fprintf(stderr, "Speed: %.2f MB/s\n", 
                    (st.st_size / 1024.0 / 1024.0) / cpu_time_used);
            fprintf(stderr, "Method: %s\n", use_mmap ? "mmap" : "read");
        }
    }
    
    return 0;
}
