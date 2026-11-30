# PulmoScope

> **Aviso:** Ferramenta didática de segmentação. Não possui finalidade diagnóstica e não deve ser usada para decisões clínicas.

Protótipo educacional para processamento, segmentação e visualização de imagens médicas (cortes axiais de Tomografia Computadorizada), desenvolvido para fins acadêmicos (Projeto 19 — Segmentação de Pulmões em Tomografia Computadorizada). Interface modular em React, backend em FastAPI com OpenCV e aceleração opcional por GPU (kernel CUDA próprio).

| Camada | Tecnologias |
|---|---|
| Frontend | React, Vite, Tailwind CSS v4, Lucide Icons |
| Backend | Python, FastAPI, OpenCV, NumPy |
| GPU (opcional) | CUDA C/C++ (`nvcc`), biblioteca compartilhada chamada via `ctypes` |

---

## Como executar

### Execução rápida (script)

Na raiz do repositório, o `run.sh` cria/ativa o `venv`, instala dependências se necessário, compila a biblioteca CUDA (quando o `nvcc` está disponível e o `.so` ainda não existe) e sobe backend e frontend juntos:

```bash
git clone https://github.com/CeciAlves/ip-pulmoscope.git
cd ip-pulmoscope
chmod +x run.sh
./run.sh
```

A aplicação abre em `http://localhost:5173` e a API em `http://localhost:8000` (`/docs`). Pressione `Ctrl+C` para encerrar ambos.

### Passo a passo manual

**Pré-requisitos:** Git, Python 3.10+, Node.js 20+ e npm (Tailwind v4 exige Node 20+). Para o motor GPU: GPU NVIDIA com driver recente e CUDA Toolkit (`nvcc`); no Windows/WSL2, o driver fica no Windows, o `nvidia-smi` deve funcionar no WSL e o toolkit deve ser instalado com o pacote para *WSL-Ubuntu*.

#### 1. Clonar o repositório

```bash
git clone https://github.com/CeciAlves/ip-pulmoscope.git
cd ip-pulmoscope
```

#### 2. Biblioteca CUDA (opcional — antes de subir o backend)

Compile o kernel em `backend/cuda/threshold.cu` antes de iniciar a API, pois o servidor carrega a biblioteca na inicialização:

```bash
make -C backend/cuda              # gera backend/cuda/libthreshold.so
```

Para versões do `nvcc` anteriores à 11.5 ou caminho alternativo, informe `ARCH=sm_XX` (ex.: `ARCH=sm_86` para RTX 30xx) ou defina `PULMOSCOPE_CUDA_LIB`.

Opcionalmente, há um executável de demonstração em C++ (`backend/cuda/main.cu`, requer `libopencv-dev`):

```bash
make -C backend/cuda cli
backend/cuda/threshold_cli frontend/public/amostras/meio.png mascara.png 120
```

Sem a biblioteca, toolkit ou placa NVIDIA, o sistema continua funcionando e faz fallback automático para a CPU.

#### 3. Backend (FastAPI)

A partir da raiz do projeto:

```bash
cd backend
python3 -m venv venv
source venv/bin/activate          # Windows: venv\Scripts\activate
pip install --upgrade pip
pip install -r requirements.txt
PYTHONPATH=. uvicorn main:app --reload --port 8000
```

No PowerShell: `$env:PYTHONPATH="."; uvicorn main:app --reload --port 8000`.

#### 4. Frontend (React + Vite)

Em outro terminal, a partir da raiz do projeto:

```bash
cd frontend
npm install
npm run dev                       # http://localhost:5173
```

### Solução de problemas

* **Ambiente e versões (`python` / `node` antigos ou pacotes ausentes):** confira se o `(venv)` está ativo (fora dele, no Linux, use `python3`). Se o sistema tiver Python 3.8 ou Node 18, isole com Conda:
  ```bash
  conda create -y -n pulmoscope -c conda-forge python=3.11 nodejs=20
  conda activate pulmoscope
  ```
* **Conexão com a API (`"Erro ao comunicar com o backend"`):** garanta que o `uvicorn` está ativo na porta `8000`.
* **GPU e compilação (`libthreshold.so` ausente, fallback para CPU ou `unsupported GNU version`):** confira `nvidia-smi`, `nvcc --version` e a existência de `backend/cuda/libthreshold.so`, reiniciando o servidor após compilar. Se o `nvcc` rejeitar o `g++` padrão, passe um compilador compatível:
  ```bash
  make -C backend/cuda NVCC="nvcc -ccbin g++-12"
  ```
* **Build do frontend (`"Cannot find native binding"`):** reinstale as dependências com `npm ci` dentro de `frontend/`.

---

## Pipeline de segmentação

O processamento ocorre em oito etapas (constantes ajustáveis em `backend/src/services/segmentation_service.py`):


O sistema transforma a imagem em uma máscara dos pulmões em oito etapas.

1. **Leitura da imagem.** A imagem é aberta em tons de cinza com o OpenCV, de modo que cada pixel passa a ter um único valor, de 0 (preto) a 255 (branco).
2. **Limiarização.** Em seguida, define-se um valor de corte, o *limiar*, e todo pixel mais escuro que ele é marcado, já que o ar dos pulmões aparece escuro na tomografia. Esta é a etapa que roda na GPU (um kernel CUDA C/C++, um thread por pixel, com cópia da imagem para a placa e da máscara de volta) ou na CPU, e o limiar pode ser escolhido pelo usuário ou calculado automaticamente (método de Otsu).
3. **Identificação do corpo.** Como o ar que fica fora do paciente também é escuro, é preciso saber onde o corpo está. Para isso, pega-se tudo o que *não* é escuro (o tecido) e apagam-se as estruturas finas, como a mesa do tomógrafo (operação chamada de abertura morfológica). Depois, fica-se com a maior região restante e preenchem-se os seus buracos. O resultado é a silhueta do corpo, com os pulmões dentro dela.
4. **Separação das regiões escuras.** Os pixels escuros vizinhos são agrupados em regiões (componentes conectados), cada uma com sua área e o seu centro.
5. **Escolha das regiões que são pulmão.** Só ficam as regiões que estão quase inteiramente dentro do corpo, que não são pequenas demais (nem em área absoluta, nem em relação à maior região) e que não estão no terço da frente do corpo, onde fica o gás do estômago e do intestino. Por isso, a quantidade de regiões que sobra varia de corte para corte.
6. **Pulmão direito ou esquerdo.** Traça-se uma linha vertical no meio do corpo, e cada região é atribuída ao lado em que fica o seu centro. As regiões do mesmo lado são somadas. Pela convenção das imagens médicas, o lado esquerdo da imagem mostra o pulmão *direito* do paciente. Se uma região estiver muito perto da linha, a interface avisa que o lado pode estar trocado.
7. **Preenchimento de buracos.** Vasos e nódulos aparecem claros dentro do pulmão e deixariam furos na máscara, por isso os buracos de cada pulmão são preenchidos. Só então os pixels de cada lado são contados, o que dá a área.
8. **Comparação com uma referência (opcional).** Se o usuário enviar uma máscara desenhada por um especialista, o sistema mede o quanto ela coincide com a obtida, usando o Dice e o IoU (1 significa máscaras idênticas, e 0, nenhuma sobreposição).

---

## Decisões de projeto

| Decisão | Motivo |
|---|---|
| Limiarização na GPU; resto na CPU | Operação pixel a pixel é paralelizável; morfologia e componentes conectados ficam no OpenCV. |
| Biblioteca compartilhada via `ctypes` | Mantém `cudaMalloc`, `cudaMemcpy`, `<<<grid, bloco>>>` e `cudaFree` em C++ sem criar processo/contexto CUDA a cada requisição. |
| Fallback automático para CPU | Garante execução sem GPU e informa o motor efetivamente utilizado. |
| Pertinência ao corpo em vez de borda | A mesa do tomógrafo pode prender ar interno sem tocar as bordas; identificar o corpo primeiro elimina esse falso positivo. |
| Regiões por tamanho relativo (≥ 10%) | Cortes de ápice ou base podem ter um lado, vários fragmentos ou um único componente; manter 2 regiões fixas era rígido. |
| Filtro de posição anterior | Gás estomacal/intestinal fica dentro do corpo e tem intensidade semelhante à do pulmão, sendo separado pela posição. |
| Manter vasos/nódulos e excluir grandes vias aéreas | Preserva regiões de interesse dentro do parênquima pulmonar. |

---

## Atendimento à proposta

### Requisitos mínimos

| Requisito | Situação |
|---|---|
| Kernel de limiarização em CUDA C/C++ | **Atendido** (`threshold_inv` em `backend/cuda/threshold.cu`, compilado com `nvcc`). |
| Selecionar componentes conectados internos e gerar máscara binária | **Atendido**, com critério baseado no corpo. |
| Testar cortes, calcular área e comparar CPU × GPU | **Atendido** (6 amostras, área em pixels e `backend/benchmark.py`). |

### Mudanças e extras

* **Troca do filtro de borda por pertinência ao corpo:** evita que bolsas de ar sob a mesa do tomógrafo substituam pulmões menores.
* **Número dinâmico de regiões** baseado no tamanho relativo à maior região.
* **Extras:** Otsu automático, preenchimento de buracos, Dice/IoU, visualização por contorno, exportação em PNG/CSV, galeria de amostras, testes e benchmark.

---

## Resultados da segmentação

Avaliação sobre 6 cortes do LUNA16 em `frontend/public/amostras/` (com máscara de referência para Dice/IoU):

| Amostra | Regra original (2 maiores, borda) | Regra atual |
|---|---|---|
| Ápice | 0,996 | 0,996 |
| Meio | 0,997 | 0,997 |
| Nódulo | 0,998 | 0,998 |
| Base | 0,977 | 0,977 |
| Falha: gás | 0,598 | 0,962 |
| Falha: mesa | 0,539 | 0,998 |
| **Média (Dice)** | **0,851** | **0,988** |

> Validação restrita a 6 cortes de um mesmo volume, com ajuste de parâmetros nas amostras; não comprova generalização clínica.

---

## Testes e benchmark

```bash
cd backend
pip install pytest httpx
python -m pytest tests -v
python benchmark.py --tamanhos 512 1024 2048 4096 8192 --csv benchmark.csv
```

*(Testes de comparação GPU × CPU são ignorados quando não há GPU disponível.)*

---

## Limitações conhecidas

* **Pulmões fundidos:** tratados como um único componente quando conectados.
* **Orientação:** pressupõe paciente em decúbito dorsal com parte anterior no topo.
* **Amostragem reduzida:** 6 cortes de um volume, com calibração local.
* **Área em pixels:** sem conversão para `mm²` (interface alerta fora de `512×512`).
* **Despertar da GPU:** após ~20 s ociosa, a primeira requisição pode ter latência extra além das métricas de kernel/cópia.
* **URL da API:** fixa em `http://localhost:8000` em `frontend/src/services/api.ts`.

---

## Conclusão

O PulmoScope cumpre o objetivo da proposta. A aplicação carrega cortes de TC, limiariza a imagem com um kernel CUDA, seleciona as regiões internas ao corpo que correspondem aos pulmões e apresenta a máscara, a sobreposição sobre a imagem original e a área segmentada em pixels. A parte mais delicada do trabalho não foi a limiarização, e sim decidir quais regiões escuras são de fato pulmão. A regra inicial, que descartava o que toca a borda e ficava com as duas maiores regiões, falhava justamente nos cortes em que a mesa do tomógrafo ou o gás do abdômen formavam regiões escuras grandes e internas. Ao trocá-la por critérios baseados no corpo, no tamanho relativo e na posição, o Dice médio nas seis amostras subiu de 0,85 para 0,99, embora essa validação seja pequena e os parâmetros tenham sido ajustados nas próprias amostras.

Na comparação entre CPU e GPU, o comportamento observado na prática trouxe aprendizados importantes sobre computação heterogênea. Na primeira execução após iniciar o servidor (ou após um período de ociosidade), o tempo na GPU é significativamente mais alto devido à inicialização do contexto CUDA e ao despertar da placa de estados de baixo consumo. Nas execuções seguintes, o desempenho estabiliza, mas ainda oscila, inclusive naturalmente de corte para corte conforme a quantidade e o formato das regiões internas analisadas. Em regime estável, os tempos totais de processamento ficam muito próximos, na faixa de 15 a 20 ms na GPU contra 10 a 15 ms na CPU, uma diferença de poucos milissegundos. Isso ocorre porque, em imagens de 512x512, a limiarização é uma operação simples (uma comparação por pixel) que o OpenCV na CPU já resolve rapidamente; na GPU, o custo de transferir a imagem para a placa e trazer a máscara de volta (H2D/D2H) consome o ganho do paralelismo, enquanto o restante do pipeline continua na CPU. A aceleração por GPU, muito provavelmente, só traria vantagem expressiva para volumes maiores, processamento em lote de vários cortes ou se as etapas morfológicas também fossem migradas para a placa. Por isso, a GPU permanece como uma alternativa opcional, com retorno automático para a CPU quando não está disponível.

Por fim, o sistema é uma ferramenta didática: não foi validado clinicamente e não deve ser usado para diagnóstico.

---

Dados de exemplo: [LUNA16](https://luna16.grand-challenge.org/) (CC BY 4.0), derivado do LIDC-IDRI.