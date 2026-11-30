#!/usr/bin/env bash
# run.sh
# Prepara o ambiente (venv, dependências, biblioteca CUDA opcional) e sobe
# o backend e o frontend juntos. Encerra ambos ao interromper o script.

set -e

# Constantes de caminho
# resolve a raiz a partir do próprio script, permitindo executá-lo de qualquer pasta
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKEND_DIR="$ROOT_DIR/backend"
FRONTEND_DIR="$ROOT_DIR/frontend"
CUDA_DIR="$BACKEND_DIR/cuda"

# Encerramento 
# desarma o trap após executar para não repetir a saída no EXIT, e aguarda os filhos
cleanup() {
  trap - EXIT INT TERM
  echo ""
  echo "Encerrando servidores..."
  [[ -n "${BACKEND_PID:-}" ]] && kill "$BACKEND_PID" 2>/dev/null || true
  [[ -n "${FRONTEND_PID:-}" ]] && kill "$FRONTEND_PID" 2>/dev/null || true
  wait "${BACKEND_PID:-}" "${FRONTEND_PID:-}" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

# 1. Backend: ambiente virtual e dependências
# cria o venv apenas na primeira execução para reaproveitar pacotes instalados
cd "$BACKEND_DIR"
if [ ! -d "venv" ]; then
  echo "Criando ambiente virtual do backend..."
  python3 -m venv venv
fi
source venv/bin/activate

echo "Verificando dependências do backend..."
pip install --upgrade pip -q
pip install -r requirements.txt -q

# 2. GPU (opcional): compilação do kernel CUDA
# precisa ocorrer antes de subir a API, pois o servidor carrega o .so ao iniciar;
# sem nvcc ou em caso de falha, o backend usa fallback automático para CPU
if command -v nvcc >/dev/null 2>&1 && [ ! -f "$CUDA_DIR/libthreshold.so" ]; then
  echo "Compilando biblioteca CUDA..."
  make -C "$CUDA_DIR" || echo "Aviso: falha ao compilar libthreshold.so; seguindo com fallback para CPU."
fi

# 3. Inicialização do backend
# roda em segundo plano e guarda o PID para encerramento no cleanup
PYTHONPATH=. uvicorn main:app --reload --port 8000 &
BACKEND_PID=$!

# 4. Frontend: dependências e servidor de desenvolvimento
# instala node_modules apenas se ainda não existir
cd "$FRONTEND_DIR"
if [ ! -d "node_modules" ]; then
  echo "Instalando dependências do frontend..."
  npm install
fi

npm run dev &
FRONTEND_PID=$!

# 5. Aguarda os processos até interrupção do usuário
echo "Backend em http://localhost:8000 | Frontend em http://localhost:5173"
echo "Pressione Ctrl+C para encerrar."
wait