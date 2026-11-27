/**
 * main.cu
 * Executável de demonstração no padrão da disciplina: carrega a imagem em tons
 * de cinza com OpenCV (C++), faz a limiarização na GPU com o mesmo núcleo usado
 * pela API (threshold_inv_gpu, em threshold.cu), salva a máscara e imprime os tempos.
 * Também limiariza na CPU (cv::threshold) para conferir que as máscaras são iguais.
 *
 * Uso:
 *   ./threshold_cli <entrada.png> [saida.png] [limiar]
 *   (padrões: mascara.png e limiar 120)
 */

#include <cstdio>
#include <cstdlib>
#include <string>

#include <opencv2/core.hpp>
#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>

// Núcleo CUDA (definido em threshold.cu)

extern "C" int cuda_device_count(void);
extern "C" int cuda_device_name(char* buf, int tamanho);
extern "C" const char* cuda_error_text(int code);
extern "C" int threshold_inv_gpu(const unsigned char* h_in, unsigned char* h_out,
                                 int width, int height, int threshold,
                                 float* h2d_ms, float* kernel_ms, float* d2h_ms);

int main(int argc, char** argv)
{
    // Argumentos
    if (argc < 2) {
        std::fprintf(stderr, "uso: %s <entrada.png> [saida.png] [limiar]\n", argv[0]);
        return 1;
    }
    std::string entrada = argv[1];
    std::string saida = argc > 2 ? argv[2] : "mascara.png";
    int limiar = argc > 3 ? std::atoi(argv[3]) : 120;
    if (limiar < 0 || limiar > 255) {
        std::fprintf(stderr, "o limiar deve estar entre 0 e 255\n");
        return 1;
    }

    // Leitura da imagem em tons de cinza (OpenCV)
    cv::Mat img = cv::imread(entrada, cv::IMREAD_GRAYSCALE);
    if (img.empty()) {
        std::fprintf(stderr, "não foi possível ler %s\n", entrada.c_str());
        return 1;
    }
    // o kernel lê width*height bytes seguidos
    if (!img.isContinuous()) img = img.clone();

    // GPU disponível?
    if (cuda_device_count() <= 0) {
        std::fprintf(stderr, "nenhuma GPU CUDA disponível\n");
        return 1;
    }
    char nome[256];
    if (cuda_device_name(nome, sizeof(nome)) == 0) std::printf("GPU: %s\n", nome);

    // Limiarização na GPU (cudaMalloc, H2D, kernel, D2H e cudaFree dentro do núcleo)
    cv::Mat mascara(img.rows, img.cols, CV_8UC1);
    float h2d = 0, kernel = 0, d2h = 0;
    int err = threshold_inv_gpu(img.data, mascara.data, img.cols, img.rows, limiar,
                                &h2d, &kernel, &d2h);
    if (err != 0) {
        std::fprintf(stderr, "erro CUDA %d: %s\n", err, cuda_error_text(err));
        return 1;
    }

    // Conferência com a CPU: THRESH_BINARY_INV com t = limiar - 1 marca "pixel < limiar"
    cv::Mat mascara_cpu;
    cv::threshold(img, mascara_cpu, limiar - 1, 255, cv::THRESH_BINARY_INV);
    int diferentes = cv::countNonZero(mascara != mascara_cpu);

    // Saída
    if (!cv::imwrite(saida, mascara)) {
        std::fprintf(stderr, "não foi possível salvar %s\n", saida.c_str());
        return 1;
    }

    std::printf("imagem: %s (%dx%d), limiar %d\n", entrada.c_str(), img.cols, img.rows, limiar);
    std::printf("H2D:    %8.4f ms\n", h2d);
    std::printf("kernel: %8.4f ms\n", kernel);
    std::printf("D2H:    %8.4f ms\n", d2h);
    std::printf("pixels marcados: %d\n", cv::countNonZero(mascara));
    std::printf("pixels diferentes da CPU: %d\n", diferentes);
    std::printf("máscara salva em %s\n", saida.c_str());
    return diferentes == 0 ? 0 : 2;
}
