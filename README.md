# obs-deploy GitHub Action

Composite action que atualiza a imagem de um serviço no obs e aguarda
a conclusão do deployment.

## Uso (mesma org, action local)

Copia este directório para `.github/actions/obs-deploy/` no repo do
serviço. Depois:

```yaml
- uses: ./.github/actions/obs-deploy
  with:
    obs-url: ${{ secrets.OBS_URL }}
    obs-api-key: ${{ secrets.OBS_API_KEY }}
    service: vendas
    image: ghcr.io/empresa/vendas:${{ github.sha }}
```

## Uso (publicado num repo dedicado)

Cria um repo `obs-containers/deploy-action` com o conteúdo deste
directório no root, faz tag `v1`. Depois:

```yaml
- uses: obs-containers/deploy-action@v1
  with:
    obs-url: ${{ secrets.OBS_URL }}
    obs-api-key: ${{ secrets.OBS_API_KEY }}
    service: vendas
    image: ghcr.io/empresa/vendas:${{ github.sha }}
```

## Inputs

| Nome | Obrigatório | Default | Descrição |
|------|-------------|---------|-----------|
| `obs-url` | sim | — | URL base do obs |
| `obs-api-key` | sim | — | api_key com permissão de deploy |
| `service` | sim | — | Nome do serviço |
| `image` | sim | — | Imagem completa com tag (`registry/repo:tag`) |
| `timeout` | não | `300` | Tempo máximo de espera em segundos |
| `poll-interval` | não | `5` | Intervalo entre polls em segundos |

## Outputs

| Nome | Descrição |
|------|-----------|
| `revision` | Revisão resultante |
| `previous-revision` | Revisão anterior |
| `deployment-id` | ID do deployment criado (vazio se imagem não mudou) |
| `image-changed` | `true` ou `false` |
| `status` | `completed`, `failed`, `rolled_back`, `timeout`, `no-op` ou `error` |

## Exemplo completo

```yaml
name: deploy
on:
  push:
    branches: [main]

jobs:
  deploy:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      packages: write
    steps:
      - uses: actions/checkout@v4

      - uses: docker/login-action@v3
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}

      - id: build
        uses: docker/build-push-action@v5
        with:
          push: true
          tags: ghcr.io/${{ github.repository }}:${{ github.sha }}

      - id: deploy
        uses: ./.github/actions/obs-deploy
        with:
          obs-url: ${{ secrets.OBS_URL }}
          obs-api-key: ${{ secrets.OBS_API_KEY }}
          service: vendas
          image: ghcr.io/${{ github.repository }}:${{ github.sha }}

      - run: |
          echo "Status: ${{ steps.deploy.outputs.status }}"
          echo "Revision: ${{ steps.deploy.outputs.revision }}"
```

## Requisitos do runner

- `bash`, `curl`, `jq` (todos pré-instalados em `ubuntu-latest`)

## Falhas

- `status=error` — falha HTTP ao chamar `PUT image`
- `status=failed` ou `rolled_back` — deployment terminou com erro (rollback automático)
- `status=timeout` — deployment não fechou no tempo definido
- `status=no-op` — imagem já estava actual, nada feito
- `status=completed` — sucesso

A action sai com código `1` para `error`, `failed`, `rolled_back`, `timeout` e código `0` para `completed` e `no-op`.
