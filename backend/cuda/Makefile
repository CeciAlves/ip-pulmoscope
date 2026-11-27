# Makefile
# Compila o kernel de limiarização (threshold.cu) como biblioteca compartilhada,
# carregada pelo backend em Python via ctypes.
#
# Uso (a partir da raiz do projeto):
#   make -C backend/cuda                  # gera libthreshold.so
#   make -C backend/cuda ARCH=sm_86       # se -arch=native não for aceito
#   make -C backend/cuda cli              # executável de demonstração (precisa do OpenCV C++)
#   make -C backend/cuda clean

# compilador e arquitetura da GPU (native = a placa desta máquina)
NVCC  ?= nvcc
ARCH  ?= native
FLAGS  = -O2 -arch=$(ARCH) -Xcompiler -fPIC,-Wall

LIB = libthreshold.so
CLI = threshold_cli

# OpenCV para C++ (pacote libopencv-dev), só para o executável
OPENCV_CFLAGS = $(shell pkg-config --cflags opencv4)
OPENCV_LIBS   = -lopencv_core -lopencv_imgcodecs -lopencv_imgproc

# Alvos

.PHONY: lib cli clean

lib: $(LIB)

$(LIB): threshold.cu
	$(NVCC) $(FLAGS) -shared -o $@ $<

# executável no padrão da disciplina: o mesmo núcleo, ligado ao OpenCV C++
cli: $(CLI)

$(CLI): main.cu threshold.cu
	$(NVCC) -O2 -arch=$(ARCH) $(OPENCV_CFLAGS) -o $@ main.cu threshold.cu $(OPENCV_LIBS)

clean:
	rm -f $(LIB) $(CLI)
