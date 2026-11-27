/**
 * threshold.cu
 * Limiarização invertida de imagens em tons de cinza na GPU (CUDA C/C++).
 * Compilado como biblioteca compartilhada (libthreshold.so) e chamado pelo
 * backend em Python via ctypes (src/services/cuda_threshold.py).
 *
 * Regra: pixel < limiar -> 255, senão 0 (a mesma do motor de CPU).
 *
 * Fluxo de threshold_inv_gpu (padrão da disciplina):
 *  1. cudaMalloc da entrada e da saída na GPU
 *  2. cudaMemcpy host -> device (H2D)
 *  3. lançamento do kernel <<<grid, bloco>>>
 *  4. cudaMemcpy device -> host (D2H)
 *  5. cudaFree de tudo, inclusive nos caminhos de erro
 * Os tempos de H2D, kernel e D2H são medidos com eventos CUDA.
 */

#include <cuda_runtime.h>
#include <stddef.h>
#include <string.h>

// Configuração

// blocos 16x16: 256 threads por bloco, um thread por pixel
#define BLOCK_X 16
#define BLOCK_Y 16

// interrompe em caso de erro: guarda o código e pula para a liberação
#define CUDA_CHECK(chamada)              \
    do {                                 \
        err = (chamada);                 \
        if (err != cudaSuccess) goto fim; \
    } while (0)

// Kernel

// threads vizinhas em x leem e escrevem bytes vizinhos (acesso coalescido)
extern "C" __global__
void threshold_inv(const unsigned char* in, unsigned char* out,
                   int width, int height, int threshold)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= width || y >= height) return;

    int idx = y * width + x;
    out[idx] = (in[idx] < threshold) ? 255 : 0;
}

// Auxiliares

// grade com blocos suficientes para cobrir a imagem inteira
static dim3 grade_para(int width, int height)
{
    return dim3((width + BLOCK_X - 1) / BLOCK_X, (height + BLOCK_Y - 1) / BLOCK_Y);
}

// Funções exportadas (interface em C, usada pelo ctypes)

// quantidade de GPUs CUDA visíveis (0 se nenhuma; negativo em caso de erro)
extern "C" int cuda_device_count(void)
{
    int n = 0;
    cudaError_t err = cudaGetDeviceCount(&n);
    // sem driver ou sem placa não é erro: só não há GPU
    if (err == cudaErrorNoDevice || err == cudaErrorInsufficientDriver) return 0;
    if (err != cudaSuccess) return -(int)err;
    return n;
}

// nome da GPU 0, copiado para buf. Retorna 0 se deu certo, ou o código de erro do CUDA
extern "C" int cuda_device_name(char* buf, int tamanho)
{
    if (buf == NULL || tamanho <= 0) return (int)cudaErrorInvalidValue;
    cudaDeviceProp props;
    cudaError_t err = cudaGetDeviceProperties(&props, 0);
    if (err != cudaSuccess) return (int)err;
    strncpy(buf, props.name, tamanho - 1);
    buf[tamanho - 1] = '\0';
    return 0;
}

// texto do código de erro, para mensagens
extern "C" const char* cuda_error_text(int code)
{
    return cudaGetErrorString((cudaError_t)code);
}

// limiarização invertida. Entrada e saída ficam na memória da CPU (width*height bytes).
// retorna 0 se deu certo, ou o código de erro do CUDA
extern "C" int threshold_inv_gpu(const unsigned char* h_in, unsigned char* h_out,
                                 int width, int height, int threshold,
                                 float* h2d_ms, float* kernel_ms, float* d2h_ms)
{
    cudaError_t err = cudaSuccess;
    unsigned char* d_in = NULL;
    unsigned char* d_out = NULL;
    cudaEvent_t e0 = NULL, e1 = NULL, e2 = NULL, e3 = NULL;

    // tamanho em size_t para não estourar em imagens grandes
    size_t bytes = (size_t)width * (size_t)height;
    dim3 bloco(BLOCK_X, BLOCK_Y);
    dim3 grid = grade_para(width, height);

    // descarta um erro deixado por uma chamada anterior, para não confundir com o desta
    cudaGetLastError();

    // eventos medem o tempo no próprio dispositivo
    CUDA_CHECK(cudaEventCreate(&e0));
    CUDA_CHECK(cudaEventCreate(&e1));
    CUDA_CHECK(cudaEventCreate(&e2));
    CUDA_CHECK(cudaEventCreate(&e3));

    // alocação na GPU (fora dos tempos medidos)
    CUDA_CHECK(cudaMalloc((void**)&d_in, bytes));
    CUDA_CHECK(cudaMalloc((void**)&d_out, bytes));

    // H2D: copia a imagem da memória da CPU para a GPU
    CUDA_CHECK(cudaEventRecord(e0));
    CUDA_CHECK(cudaMemcpy(d_in, h_in, bytes, cudaMemcpyHostToDevice));
    CUDA_CHECK(cudaEventRecord(e1));

    // kernel: pixels abaixo do limiar viram 255, os demais 0
    threshold_inv<<<grid, bloco>>>(d_in, d_out, width, height, threshold);
    // erros de lançamento só aparecem aqui (o kernel é assíncrono)
    CUDA_CHECK(cudaGetLastError());
    CUDA_CHECK(cudaEventRecord(e2));

    // D2H: traz a máscara de volta para a CPU
    CUDA_CHECK(cudaMemcpy(h_out, d_out, bytes, cudaMemcpyDeviceToHost));
    CUDA_CHECK(cudaEventRecord(e3));

    // espera o último evento e calcula cada intervalo
    CUDA_CHECK(cudaEventSynchronize(e3));
    CUDA_CHECK(cudaEventElapsedTime(h2d_ms, e0, e1));
    CUDA_CHECK(cudaEventElapsedTime(kernel_ms, e1, e2));
    CUDA_CHECK(cudaEventElapsedTime(d2h_ms, e2, e3));

fim:
    // libera tudo, com ou sem erro (cudaFree e cudaEventDestroy aceitam nulo)
    cudaFree(d_in);
    cudaFree(d_out);
    if (e0) cudaEventDestroy(e0);
    if (e1) cudaEventDestroy(e1);
    if (e2) cudaEventDestroy(e2);
    if (e3) cudaEventDestroy(e3);
    return (int)err;
}

// benchmark: copia a imagem uma vez e mede só o kernel, repetido n vezes.
// tempos recebe n valores em ms. Retorna 0 se deu certo, ou o código de erro do CUDA
extern "C" int threshold_inv_kernel_bench(const unsigned char* h_in, int width, int height,
                                          int threshold, int aquecimento, int n, float* tempos)
{
    cudaError_t err = cudaSuccess;
    unsigned char* d_in = NULL;
    unsigned char* d_out = NULL;
    cudaEvent_t inicio = NULL, final_ = NULL;

    size_t bytes = (size_t)width * (size_t)height;
    dim3 bloco(BLOCK_X, BLOCK_Y);
    dim3 grid = grade_para(width, height);

    // descarta um erro deixado por uma chamada anterior
    cudaGetLastError();

    CUDA_CHECK(cudaEventCreate(&inicio));
    CUDA_CHECK(cudaEventCreate(&final_));
    CUDA_CHECK(cudaMalloc((void**)&d_in, bytes));
    CUDA_CHECK(cudaMalloc((void**)&d_out, bytes));
    CUDA_CHECK(cudaMemcpy(d_in, h_in, bytes, cudaMemcpyHostToDevice));

    // aquecimento descartado
    for (int i = 0; i < aquecimento; i++) {
        threshold_inv<<<grid, bloco>>>(d_in, d_out, width, height, threshold);
    }
    CUDA_CHECK(cudaGetLastError());
    CUDA_CHECK(cudaDeviceSynchronize());

    // cada execução medida entre dois eventos
    for (int i = 0; i < n; i++) {
        CUDA_CHECK(cudaEventRecord(inicio));
        threshold_inv<<<grid, bloco>>>(d_in, d_out, width, height, threshold);
        CUDA_CHECK(cudaGetLastError());
        CUDA_CHECK(cudaEventRecord(final_));
        CUDA_CHECK(cudaEventSynchronize(final_));
        CUDA_CHECK(cudaEventElapsedTime(&tempos[i], inicio, final_));
    }

fim:
    cudaFree(d_in);
    cudaFree(d_out);
    if (inicio) cudaEventDestroy(inicio);
    if (final_) cudaEventDestroy(final_);
    return (int)err;
}
