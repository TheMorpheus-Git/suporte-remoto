# Suporte remoto — versão própria do RustDesk

Base: RustDesk 1.5.3 (AGPL-3.0). Alterações desta cópia:

- `src/common.rs` (`apply_brand`): nome do aplicativo, servidor e chave embutidos na compilação
  (variáveis `BRAND_APP_NAME`, `BRAND_SERVER`, `BRAND_KEY`, `BRAND_DISPLAY_NAME`). O servidor e a chave
  ficam travados e a tela de servidor some para o cliente. Sem essas variáveis, o programa é o RustDesk normal.
- `src/client.rs`: nome do técnico mostrado ao cliente = `display-name` em `[options]` do
  `%AppData%\<NomeDoApp>\config\<NomeDoApp>2.toml` deste computador; senão o nome padrão da marca.
- `brand/marketingcerto` e `brand/botsender`: ícones e logos (tela inicial clara/escura) de cada marca.
- `src/lang.rs`: nos textos, "RustDesk" vira o nome da marca com espaços (`BRAND_TITLE`).
- `.github/workflows/suporte-build.yml`: compila as duas marcas para Windows x64.

Servidor: `suporte.marketingcerto.com` (hbbs/hbbr no Windows Server, portas TCP 21115-21117 e UDP 21116).
Para trocar de servidor: mude `BRAND_SERVER`/`BRAND_KEY` no workflow e compile de novo.

Código-fonte disponível conforme a AGPL: este repositório.
