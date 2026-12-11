# NetAdmin

Projeto escolar de **Sistemas Operacionais Abertos**. O NetAdmin é um utilitário em Shell Script que reúne diagnósticos de rede e análise de logs HTTP no terminal do Linux.

## Funcionalidades

- Exibe interfaces de rede, endereços IP e rotas.
- Testa conectividade por ICMP com um destino ou uma lista de destinos.
- Lista portas TCP e UDP em escuta e verifica portas locais específicas.
- Analisa logs de acesso HTTP e registra resultados em um histórico de auditoria.

## Como executar

Use `sh` no Linux com os pacotes `iproute2`, `iputils-ping` e `util-linux` instalados. Execute os comandos na pasta do projeto.

```sh
sh netadmin.sh -h
sh netadmin.sh -i -v
sh netadmin.sh -p 127.0.0.1
sh netadmin.sh -c 631,443
sh netadmin.sh -i -s -o auditoria.txt
```

A opção `-v` detalha o diagnóstico. Com `-o`, cada execução acrescenta uma entrada ao arquivo de auditoria.

## Guia e testes

O [guia de execução e testes em PDF](guia-netadmin.pdf) descreve as opções e reúne capturas da validação em Linux. Os testes incluem a detecção da porta TCP 631, o rastreamento com `sh -x`, o processamento de logs HTTP e cenários de falha de DNS, ausência de rota e perda de pacotes em rede isolada.
