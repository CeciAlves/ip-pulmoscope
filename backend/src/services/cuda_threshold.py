"""
cuda_threshold.py
Ponte (ctypes) entre o Python e a limiarização em CUDA C/C++
(backend/cuda/threshold.cu, compilada em libthreshold.so com `make -C backend/cuda`).

Localiza e carrega a biblioteca, converte os tipos e expõe:
 - available(): há biblioteca e GPU utilizáveis.
 - threshold(img, threshold) -> (máscara, tempo do kernel, tempo de cópia), em ms.
Sem a biblioteca, sem driver ou sem placa, available() devolve False.
"""

import ctypes
import logging
import os
from pathlib import Path
from typing import List, Optional, Tuple

import numpy as np

logger = logging.getLogger(__name__)

# Carregamento da biblioteca

# caminho padrão: backend/cuda/libthreshold.so (pode ser trocado pela variável de ambiente)
_DEFAULT_LIB = Path(__file__).resolve().parents[2] / "cuda" / "libthreshold.so"
LIB_PATH = Path(os.environ.get("PULMOSCOPE_CUDA_LIB", _DEFAULT_LIB))

_u8_ptr = ctypes.POINTER(ctypes.c_ubyte)
_f32_ptr = ctypes.POINTER(ctypes.c_float)


def _load() -> Optional[ctypes.CDLL]:
    """Carrega a biblioteca e declara as assinaturas. Retorna None se não for possível."""
    if not LIB_PATH.exists():
        logger.warning("Biblioteca CUDA não encontrada em %s: compile com `make -C backend/cuda`.", LIB_PATH)
        return None
    try:
        lib = ctypes.CDLL(str(LIB_PATH))
    except OSError:
        logger.exception("Falha ao carregar %s.", LIB_PATH)
        return None

    lib.cuda_device_count.argtypes = []
    lib.cuda_device_count.restype = ctypes.c_int

    lib.cuda_device_name.argtypes = [ctypes.c_char_p, ctypes.c_int]
    lib.cuda_device_name.restype = ctypes.c_int

    lib.cuda_error_text.argtypes = [ctypes.c_int]
    lib.cuda_error_text.restype = ctypes.c_char_p

    lib.threshold_inv_gpu.argtypes = [
        _u8_ptr, _u8_ptr, ctypes.c_int, ctypes.c_int, ctypes.c_int,
        _f32_ptr, _f32_ptr, _f32_ptr,
    ]
    lib.threshold_inv_gpu.restype = ctypes.c_int

    lib.threshold_inv_kernel_bench.argtypes = [
        _u8_ptr, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, _f32_ptr,
    ]
    lib.threshold_inv_kernel_bench.restype = ctypes.c_int
    return lib


_lib = _load()


# Auxiliares

def _check(code: int) -> None:
    """Transforma o código de erro do CUDA em exceção, com a mensagem do próprio CUDA."""
    if code != 0:
        texto = _lib.cuda_error_text(code).decode(errors="replace")
        raise RuntimeError(f"Erro CUDA {code}: {texto}")


def _prepare(img: np.ndarray) -> np.ndarray:
    """Garante imagem 2D, uint8 e contígua na memória (o kernel lê width*height bytes seguidos)."""
    if img.ndim != 2 or img.dtype != np.uint8:
        raise ValueError("A limiarização na GPU espera uma imagem 2D em uint8.")
    return np.ascontiguousarray(img)


# Interface pública

def available() -> bool:
    """Há biblioteca carregada e pelo menos uma GPU CUDA."""
    if _lib is None:
        return False
    n = _lib.cuda_device_count()
    if n < 0:
        logger.warning("Erro ao consultar as GPUs: %s", _lib.cuda_error_text(-n).decode(errors="replace"))
        return False
    return n > 0


def device_name() -> str:
    """Nome da GPU 0."""
    buf = ctypes.create_string_buffer(256)
    _check(_lib.cuda_device_name(buf, len(buf)))
    return buf.value.decode(errors="replace")


def threshold(img: np.ndarray, threshold: int) -> Tuple[np.ndarray, float, float]:
    """Limiarização na GPU. Retorna (máscara, tempo do kernel, tempo de cópia H2D + D2H), em ms."""
    img = _prepare(img)
    height, width = img.shape
    mask = np.empty_like(img)
    h2d, kernel, d2h = ctypes.c_float(), ctypes.c_float(), ctypes.c_float()

    _check(_lib.threshold_inv_gpu(
        img.ctypes.data_as(_u8_ptr), mask.ctypes.data_as(_u8_ptr),
        width, height, int(threshold),
        ctypes.byref(h2d), ctypes.byref(kernel), ctypes.byref(d2h),
    ))
    return mask, kernel.value, h2d.value + d2h.value


def kernel_bench(img: np.ndarray, threshold: int, n: int, aquecimento: int) -> List[float]:
    """Benchmark: imagem já na GPU, mede só o kernel n vezes (ms)."""
    img = _prepare(img)
    height, width = img.shape
    tempos = (ctypes.c_float * n)()
    _check(_lib.threshold_inv_kernel_bench(
        img.ctypes.data_as(_u8_ptr), width, height, int(threshold), aquecimento, n, tempos,
    ))
    return list(tempos)
