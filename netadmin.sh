#!/bin/sh
# NetAdmin — diagnóstico e auditoria local de servidores Linux.
# Uso e exemplos: sh netadmin.sh -h

# Padroniza a saída dos utilitários e desativa expansão de nomes ao ler campos.
export LC_ALL=C
set -f
umask 077

options=':ip:P:sc:l:o:vh'
verbose=0
report=''
report_buffer=''
work=''
tab=$(printf '\t')
cr=$(printf '\r')

usage() {
    echo 'NetAdmin — diagnóstico e auditoria local de servidores Linux'
    printf '%s\n' \
        'Uso: sh netadmin.sh [verificações] [-o ARQUIVO] [-v]' \
        '  -i           Servidor, interfaces, endereços IP e rotas' \
        '  -p DESTINO   Teste ICMP de um endereço IP ou nome de host' \
        '  -P ARQUIVO   Teste ICMP dos destinos de um arquivo, um por linha' \
        '  -s           Listagem dos sockets TCP e UDP em escuta local' \
        '  -c PORTAS    Conferência de portas locais, separadas por vírgula' \
        '  -l ARQUIVO   Resumo de um log de acessos HTTP (Apache/Nginx)' \
        '  -o ARQUIVO   Acrescenta a execução ao relatório; sozinho, roda -i -s' \
        '  -v           Modo detalhado' \
        '  -h           Esta ajuda' \
        'Exemplo: sh netadmin.sh -i -p 127.0.0.1 -s -c 22,80,443 -v -o auditoria.txt'
}

# Cada mensagem aparece no terminal e, se solicitado, no mesmo histórico.
line() {
    printf "$@"
    if [ -n "$report_buffer" ] && ! printf "$@" >> "$report_buffer"; then
        printf '%s\n' 'ERRO: falha ao gravar o relatório temporário.' >&2
        exit 1
    fi
}

error() {
    line 'ERRO: %s\n' "$*" >&2
}

section() {
    if [ "$verbose" -eq 1 ]; then
        line '\n=== %s (MODO DETALHADO) ===\n' "$1"
    else
        line '\n=== %s ===\n' "$1"
    fi
}

need() {
    missing=0
    for utility do
        if command -v "$utility" >/dev/null 2>&1; then
            continue
        fi
        case $utility in
            ip|ss) package=' (pacote iproute2)' ;;
            ping) package=' (pacote iputils-ping)' ;;
            flock) package=' (pacote util-linux)' ;;
            *) package='' ;;
        esac
        error "comando $utility indisponível$package."
        missing=1
    done
    return "$missing"
}

capture() {
    capture_file=$1
    shift
    if "$@" > "$capture_file" 2> "$work/stderr"; then
        return 0
    fi
    capture_detail=$(cat "$work/stderr")
    error "falha ao executar $*: ${capture_detail:-sem mensagem do comando}."
    return 1
}

readable_file() {
    if [ ! -e "$1" ]; then
        error "arquivo de entrada inexistente: $1"
        return 1
    fi
    if [ ! -f "$1" ] || [ ! -r "$1" ]; then
        error "a entrada deve ser um arquivo regular com permissão de leitura: $1"
        return 1
    fi
}

link_field() {
    field_key=$1
    shift
    # A saída do ip separa os campos com espaços. A expansão abaixo é intencional.
    set -- $1
    while [ "$#" -gt 1 ]; do
        case $field_key:$1 in
            mtu:mtu|mac:link/*) printf '%s' "$2"; return ;;
        esac
        shift
    done
}

interfaces() {
    section 'DIAGNÓSTICO DE REDE'
    need hostname date ip || return 1
    if [ "$verbose" -eq 1 ]; then
        need uname uptime || return 1
    fi
    capture "$work/links" ip -o link show || return 1
    capture "$work/addresses" ip -o address show || return 1
    capture "$work/routes" ip route show || return 1
    capture "$work/host" hostname || return 1
    capture "$work/date" date '+%Y-%m-%d %H:%M:%S %z' || return 1

    line 'Servidor: %s\nData e hora: %s\n' "$(cat "$work/host")" "$(cat "$work/date")"
    if [ "$verbose" -eq 1 ]; then
        capture "$work/uname" uname -sr || return 1
        capture "$work/uptime" uptime -p || return 1
        line 'Sistema e kernel: %s\nTempo ligado: %s\n' \
            "$(cat "$work/uname")" "$(cat "$work/uptime")"
    fi

    total_links=0
    up_links=0
    no_ipv4=0
    alerts=0
    line '\nInterfaces de rede\n'
    while read -r link_index iface metadata; do
        [ -n "$iface" ] || continue
        iface=${iface%:}
        iface=${iface%%@*}
        [ "$iface" != lo ] || continue
        total_links=$((total_links + 1))

        flags=${metadata#*<}
        flags=${flags%%>*}
        case ,$flags, in
            *,UP,*) state='ATIVA'; up_links=$((up_links + 1)) ;;
            *) state='DESATIVADA' ;;
        esac

        ipv4=''
        ipv6=''
        while read -r addr_index addr_iface family cidr other; do
            [ "${addr_iface%%@*}" = "$iface" ] || continue
            case $family in
                inet) ipv4=${ipv4:+$ipv4, }$cidr ;;
                inet6) ipv6=${ipv6:+$ipv6, }$cidr ;;
            esac
        done < "$work/addresses"
        if [ -z "$ipv4" ]; then
            no_ipv4=$((no_ipv4 + 1))
        fi

        line '\n%s\n  Estado: %s\n  IPv4: %s\n' "$iface" "$state" "${ipv4:-NÃO CONFIGURADO}"
        if [ "$verbose" -eq 1 ]; then
            mac=$(link_field mac "$metadata")
            mtu=$(link_field mtu "$metadata")
            line '  IPv6: %s\n  MAC: %s\n  MTU: %s\n' \
                "${ipv6:-NÃO CONFIGURADO}" "${mac:-indisponível}" "${mtu:-indisponível}"
        fi
        if [ "$state" = DESATIVADA ]; then
            alerts=$((alerts + 1))
            line '  ATENÇÃO: interface desativada.\n'
        elif [ -z "$ipv4" ]; then
            alerts=$((alerts + 1))
            line '  ATENÇÃO: interface ativa sem IPv4.\n'
        fi
    done < "$work/links"

    default_route=0
    line '\nRotas de rede IPv4\n'
    while IFS= read -r route; do
        line '  %s\n' "$route"
        case $route in default|default\ *) default_route=1 ;; esac
    done < "$work/routes"
    if [ "$default_route" -eq 1 ]; then
        line 'Rota padrão: CONFIGURADA\n'
    else
        alerts=$((alerts + 1))
        line 'Rota padrão: NÃO CONFIGURADA\n'
        line 'ATENÇÃO: o servidor pode não conseguir acessar redes externas.\n'
    fi
    line '\nResumo: %s interfaces, %s ativas, %s desativadas, %s sem IPv4, %s situações de atenção.\n' \
        "$total_links" "$up_links" "$((total_links - up_links))" "$no_ipv4" "$alerts"
    if [ "$verbose" -eq 1 ]; then
        line '%s\n' 'Comandos: hostname, date, uname -sr, uptime -p, ip -o link show, ip -o address show, ip route show.'
    fi
    return 0
}

connectivity() {
    target=$1
    section 'TESTE DE CONECTIVIDADE'
    line 'Destino: %s\n' "$target"
    case $target in
        ''|-*|*[!A-Za-z0-9_.:%-]*)
            error 'informe um endereço IP ou nome de host válido.'
            return 1 ;;
    esac
    need ping grep cut || return 1

    # O ping pode trazer dados úteis mesmo quando termina com erro.
    ping -n -c 4 -W 2 -- "$target" > "$work/ping" 2>&1
    ping_status=$?
    summary=$(grep -m 1 'packets transmitted' "$work/ping")
    sent=''; received=''; loss=''; rtt=''
    if [ -n "$summary" ]; then
        sent=$(printf '%s\n' "$summary" | cut -d ' ' -f 1)
        received=$(printf '%s\n' "$summary" | cut -d ',' -f 2)
        received=${received# }
        received=${received%% *}
        loss=$(printf '%s\n' "$summary" | grep -Eo '[0-9]+([.][0-9]+)?% packet loss')
        loss=${loss%% *}
        rtt=$(grep -m 1 'min/avg/max' "$work/ping")
        rtt=${rtt#*= }
        rtt=${rtt% ms}
        line 'Pacotes enviados: %s\nPacotes recebidos: %s\nPerda: %s\n' \
            "$sent" "$received" "${loss:-indisponível}"
        if [ -n "$rtt" ]; then
            average=$(printf '%s\n' "$rtt" | cut -d '/' -f 2)
            line 'Tempo médio: %s ms\n' "$average"
        fi
    fi

    if [ "$verbose" -eq 1 ]; then
        ping_header=$(grep -m 1 '^PING ' "$work/ping")
        case $ping_header in
            *'('*')'*)
                resolved=${ping_header#*\(}
                line 'Endereço IP resolvido: %s\n' "${resolved%%\)*}" ;;
        esac
        case $sent in
            1|2|3|4)
                seq=1
                while [ "$seq" -le "$sent" ]; do
                    reply=$(grep -m 1 -E "icmp_seq=$seq[[:space:]].*time[=<]" "$work/ping")
                    if [ -n "$reply" ]; then
                        elapsed=${reply#*time}
                        elapsed=${elapsed#=}
                        line 'Tentativa %s: RESPOSTA — %s\n' "$seq" "$elapsed"
                    else
                        line 'Tentativa %s: SEM RESPOSTA ICMP\n' "$seq"
                    fi
                    seq=$((seq + 1))
                done
                case $received in
                    0|1|2|3|4) line 'Pacotes perdidos: %s\n' "$((sent - received))" ;;
                esac ;;
        esac
        if [ -n "$rtt" ]; then
            line 'Tempo mínimo: %s ms\nTempo máximo: %s ms\n' \
                "${rtt%%/*}" "$(printf '%s\n' "$rtt" | cut -d '/' -f 3)"
        fi
    fi

    case $ping_status in
        0)
            if [ "$loss" = 0% ]; then
                line 'Resultado: SUCESSO\n'
            else
                line 'Resultado: SUCESSO COM AVISO DE PERDA (%s)\n' "${loss:-indisponível}"
            fi
            return 0 ;;
        1) reason='sem resposta ICMP' ;;
        *)
            if grep -Eiq 'Name or service not known|Temporary failure in name resolution|unknown host' "$work/ping"; then
                reason='nome não resolvido'
            elif grep -Eiq 'Network is unreachable|No route to host' "$work/ping"; then
                reason='rede inacessível'
            else
                reason="falha ao executar ping (código $ping_status)"
            fi ;;
    esac
    error "Resultado: FALHA — $reason."
    return 1
}

destinations_file() {
    destination_file=$1
    line '\nLista de destinos: %s\n' "$destination_file"
    readable_file "$destination_file" || return 1
    destinations_seen=0
    destination_failures=0
    while IFS= read -r entry || [ -n "$entry" ]; do
        entry=${entry%"$cr"}
        # Remove espaços nas bordas e preserva espaços no interior para validação.
        read -r target_entry <<EOF
$entry
EOF
        case $target_entry in ''|\#*) continue ;; esac
        destinations_seen=$((destinations_seen + 1))
        if ! connectivity "$target_entry"; then
            destination_failures=$((destination_failures + 1))
        fi
    done < "$destination_file" || return 1
    if [ "$destinations_seen" -eq 0 ]; then
        error "nenhum destino válido foi listado em $destination_file."
        return 1
    fi
    line 'Resumo da lista: %s destinos examinados, %s falhas.\n' "$destinations_seen" "$destination_failures"
    [ "$destination_failures" -eq 0 ]
}

prepare_sockets() {
    need ss || return 1
    capture "$work/ss_raw" ss -H -tuln || return 1
    while read -r protocol socket_state recv_queue send_queue endpoint remote rest; do
        case $protocol in tcp|udp) ;; *) continue ;; esac
        port_number=${endpoint##*:}
        case $port_number in ''|*[!0-9]*) continue ;; esac
        printf '%s\t%s\t%s\n' "$protocol" "${endpoint%:*}" "$port_number"
    done < "$work/ss_raw" > "$work/sockets"
}

socket_rows() {
    line '%-10s %-29s %s\n' 'PROTOCOLO' 'ENDEREÇO LOCAL' 'PORTA'
    while IFS="$tab" read -r protocol local_address port_number; do
        if [ -n "$1" ] && [ "$protocol" != "$1" ]; then
            continue
        fi
        line '%-10s %-29s %s\n' "$protocol" "$local_address" "$port_number"
    done < "$work/sockets"
}

list_sockets() {
    section 'SERVIÇOS E PORTAS LOCAIS'
    prepare_sockets || return 1
    if [ "$verbose" -eq 1 ]; then
        line 'Sockets TCP\n'
        socket_rows tcp
        line '\nSockets UDP\n'
        socket_rows udp
        line '\nAlcance dos endereços de escuta\n'
        tcp_total=0
        udp_total=0
        while IFS="$tab" read -r protocol local_address port_number; do
            case $protocol in tcp) tcp_total=$((tcp_total + 1)) ;; udp) udp_total=$((udp_total + 1)) ;; esac
            case $local_address in
                0.0.0.0) scope='todas as interfaces IPv4' ;;
                '[::]'|::) scope='todas as interfaces IPv6' ;;
                127.*|'[::1]'|::1) scope='somente esta máquina' ;;
                '*') scope='endereço curinga' ;;
                *) scope='endereço local específico' ;;
            esac
            line '  %s %s:%s — %s\n' "$protocol" "$local_address" "$port_number" "$scope"
        done < "$work/sockets"
        line 'Total de sockets: %s (TCP: %s, UDP: %s)\nComando: ss -H -tuln\n' \
            "$((tcp_total + udp_total))" "$tcp_total" "$udp_total"
    else
        need wc || return 1
        socket_rows ''
        count=$(wc -l < "$work/sockets")
        line 'Total de sockets: %s\n' "$((count))"
    fi
    return 0
}

check_ports() {
    section 'VERIFICAÇÃO DE PORTAS'
    case $1 in
        ''|,*|*,|*,,*|*[!0-9,]*)
            error 'informe portas inteiras separadas por vírgula, como 22,80,443.'
            return 1 ;;
    esac
    ports=''
    remaining=$1
    while :; do
        raw_port=${remaining%%,*}
        port=$raw_port
        while [ "${port#0}" != "$port" ]; do port=${port#0}; done
        if [ -z "$port" ] || [ "${#port}" -gt 5 ] || [ "$port" -gt 65535 ]; then
            error "porta fora do intervalo de 1 a 65535: $raw_port"
            return 1
        fi
        case " $ports " in *" $port "*) ;; *) ports=${ports:+$ports }$port ;; esac
        case $remaining in *,*) remaining=${remaining#*,} ;; *) break ;; esac
    done

    prepare_sockets || return 1
    found=0
    absent=0
    for port in $ports; do
        has_tcp=0
        has_udp=0
        while IFS="$tab" read -r protocol local_address port_number; do
            [ "$port_number" = "$port" ] || continue
            case $protocol in tcp) has_tcp=1 ;; udp) has_udp=1 ;; esac
            if [ "$verbose" -eq 1 ]; then
                line '  Escuta local: %s %s:%s\n' "$protocol" "$local_address" "$port_number"
            fi
        done < "$work/sockets"
        case $has_tcp:$has_udp in
            1:1) protocols='TCP e UDP' ;;
            1:0) protocols=TCP ;;
            0:1) protocols=UDP ;;
            0:0)
                absent=$((absent + 1))
                line 'Porta %s: NÃO ENCONTRADA\n' "$port"
                continue ;;
        esac
        found=$((found + 1))
        line 'Porta %s: ABERTA (%s)\n' "$port" "$protocols"
    done
    line 'Resumo: %s encontradas, %s não encontradas.\n' "$found" "$absent"
    return 0
}

# Padroniza o log num TSV privado: status, IP, método, recurso e hora.
normalize_log() {
    seen=0
    invalid=0
    first=''
    last=''
    : > "$work/log_rows" || return 1
    while read -r client ident user stamp zone method resource protocol status bytes rest || [ -n "$client" ]; do
        seen=$((seen + 1))
        last_byte=${bytes%"$cr"}
        hour=${stamp#*:}
        case $client in ''|*[!A-Fa-f0-9:.]*) invalid=$((invalid + 1)); continue ;; esac
        case $stamp in '['*:*:*:*) ;; *) invalid=$((invalid + 1)); continue ;; esac
        case $hour in [0-2][0-9]:[0-5][0-9]:[0-5][0-9]) ;; *) invalid=$((invalid + 1)); continue ;; esac
        case $zone in [+-][0-9][0-9][0-9][0-9]']') ;; *) invalid=$((invalid + 1)); continue ;; esac
        case $method:$protocol in \"?*:HTTP/*\") ;; *) invalid=$((invalid + 1)); continue ;; esac
        case $status in [1-5][0-9][0-9]) ;; *) invalid=$((invalid + 1)); continue ;; esac
        case $last_byte in -) ;; ''|*[!0-9]*) invalid=$((invalid + 1)); continue ;; esac
        method=${method#\"}
        printf '%s\t%s\t%s\t%s\t%s\n' "$status" "$client" "$method" "$resource" "$hour" \
            >> "$work/log_rows" || return 1
        first=${first:-$hour}
        last=$hour
    done < "$1"
}

rank_log() {
    rank_title=$1
    rank_column=$2
    rank_data=$3
    rank_limit=$4
    line '\n%s\n' "$rank_title"
    cut -f "$rank_column" "$rank_data" | sort | uniq -c | sort -k1,1nr -k2,2 > "$work/ranking"
    if [ ! -s "$work/ranking" ]; then
        line '  Nenhum registro.\n'
        return
    fi
    shown=0
    while read -r quantity name; do
        line '  %s: %s\n' "$name" "$quantity"
        shown=$((shown + 1))
        if [ "$rank_limit" -gt 0 ] && [ "$shown" -ge "$rank_limit" ]; then
            break
        fi
    done < "$work/ranking"
}

analyze_log() {
    section 'ANÁLISE DE LOG'
    log_path=$1
    line 'Arquivo: %s\n' "$log_path"
    readable_file "$log_path" || return 1
    need grep cut sort uniq wc || return 1
    if ! normalize_log "$log_path"; then
        error "falha ao ler ou processar $log_path."
        return 1
    fi
    valid=$(wc -l < "$work/log_rows")
    valid=$((valid))
    line 'Total de linhas: %s\nRegistros válidos: %s\nLinhas inválidas: %s\n' "$seen" "$valid" "$invalid"
    if [ "$valid" -eq 0 ]; then
        line 'ATENÇÃO: o arquivo não contém registros de acesso válidos.\n'
        return 0
    fi

    if [ "$invalid" -gt 0 ]; then
        line 'ATENÇÃO: linhas fora do formato foram desconsideradas.\n'
    fi
    cut -f 1 "$work/log_rows" | sort | uniq -c > "$work/status_counts"
    code200=0; code404=0; code500=0
    class1=0; class2=0; class3=0; class4=0; class5=0
    if [ "$verbose" -eq 1 ]; then line '\nRespostas HTTP por código\n'; fi
    while read -r quantity code; do
        case $code in 200) code200=$quantity ;; 404) code404=$quantity ;; 500) code500=$quantity ;; esac
        case $code in
            1*) class1=$((class1 + quantity)) ;;
            2*) class2=$((class2 + quantity)) ;;
            3*) class3=$((class3 + quantity)) ;;
            4*) class4=$((class4 + quantity)) ;;
            5*) class5=$((class5 + quantity)) ;;
        esac
        if [ "$verbose" -eq 1 ]; then line '  %s: %s\n' "$code" "$quantity"; fi
    done < "$work/status_counts"
    line '\nContagens pedidas\n  HTTP 200: %s\n  HTTP 404: %s\n  HTTP 500: %s\n' "$code200" "$code404" "$code500"

    limit=5
    if [ "$verbose" -eq 1 ]; then
        limit=0
        line '\nDistribuição por classe HTTP (percentual arredondado)\n'
        class=1
        for quantity in "$class1" "$class2" "$class3" "$class4" "$class5"; do
            percent=$(((100 * quantity + valid / 2) / valid))
            line '  %sxx: %s (%s%%)\n' "$class" "$quantity" "$percent"
            class=$((class + 1))
        done
    fi
    rank_log 'Acessos por IP' 2 "$work/log_rows" "$limit"
    grep -E "^[45][0-9][0-9]$tab" "$work/log_rows" > "$work/log_errors"
    rank_log 'Erros HTTP por IP (4xx e 5xx)' 2 "$work/log_errors" "$limit"
    if [ "$verbose" -eq 1 ]; then
        rank_log 'Requisições por recurso' 4 "$work/log_rows" 0
        rank_log 'Requisições por método' 3 "$work/log_rows" 0
        line '\nErros HTTP: %s (4xx: %s, 5xx: %s)\n' "$((class4 + class5))" "$class4" "$class5"
        line 'Primeira requisição: %s\nÚltima requisição: %s\n' "$first" "$last"
    fi
    return 0
}

report_inputs_are_distinct() {
    OPTIND=1
    while getopts "$options" opt; do
        case $opt in
            P|l)
                if [ "$OPTARG" = "$report" ] || [ "$OPTARG" -ef "$report" ]; then
                    error 'o caminho do relatório coincide com um arquivo de entrada.'
                    return 1
                fi ;;
        esac
    done
}

prepare_report() {
    case $report in
        */*) report_dir=${report%/*}; report_dir=${report_dir:-/} ;;
        *) report_dir=. ;;
    esac
    if [ ! -d "$report_dir" ]; then
        error "diretório do relatório inexistente: $report_dir"
        return 1
    fi
    if [ -e "$report" ] || [ -L "$report" ]; then
        if [ ! -f "$report" ] || ! ( : >> "$report" ) 2>/dev/null; then
            error "o relatório deve ser um arquivo regular gravável: $report"
            return 1
        fi
    elif [ ! -w "$report_dir" ] || [ ! -x "$report_dir" ]; then
        error "sem permissão para criar o relatório em $report_dir."
        return 1
    fi
    need flock hostname date || return 1
    capture "$work/report_host" hostname || return 1
    capture "$work/report_date" date '+%Y-%m-%d %H:%M:%S %z' || return 1
    if ! : > "$work/report"; then
        error 'não foi possível criar o relatório temporário.'
        return 1
    fi
    report_buffer=$work/report
    printf '\n=== EXECUÇÃO NETADMIN ===\nData e hora: %s\nServidor: %s\n' \
        "$(cat "$work/report_date")" "$(cat "$work/report_host")" >> "$report_buffer"
}

save_report() {
    # Bloqueia o arquivo só durante a gravação da entrada desta execução.
    if ! (flock -x 3 && cat "$report_buffer" >&3) 3>> "$report"; then
        error "não foi possível acrescentar a execução ao relatório: $report"
        return 1
    fi
    printf '\nExecução registrada em %s\n' "$report"
}

run_checks() {
    run_status=0
    OPTIND=1
    while getopts "$options" opt; do
        case $opt in
            i) interfaces || run_status=1 ;;
            p) connectivity "$OPTARG" || run_status=1 ;;
            P) destinations_file "$OPTARG" || run_status=1 ;;
            s) list_sockets || run_status=1 ;;
            c) check_ports "$OPTARG" || run_status=1 ;;
            l) analyze_log "$OPTARG" || run_status=1 ;;
        esac
    done
    return "$run_status"
}

main() {
    operations=0
    help=0
    opt_status=0
    OPTIND=1
    while getopts "$options" opt; do
        case $opt in
            p|P|c|l|o)
                case $OPTARG in
                    ''|-?*)
                        error "a opção -$opt exige argumento. Para um caminho iniciado por hífen, use ./ no início."
                        opt_status=2
                        break ;;
                esac ;;
        esac
        case $opt in
            i|p|P|s|c|l) operations=$((operations + 1)) ;;
            o) report=$OPTARG ;;
            v) verbose=1 ;;
            h) help=1 ;;
            :) error "a opção -$OPTARG exige argumento."; opt_status=2; break ;;
            \?) error "opção desconhecida: -$OPTARG"; opt_status=2; break ;;
        esac
    done
    if [ "$opt_status" -ne 0 ]; then
        usage >&2
        return "$opt_status"
    fi
    option_count=$((OPTIND - 1))
    if [ "$#" -ne "$option_count" ]; then
        # Usa shift em uma subshell para preservar as opções da segunda leitura.
        (shift "$option_count"; error "argumento posicional inesperado: $1")
        usage >&2
        return 2
    fi
    if [ "$help" -eq 1 ]; then usage; return 0; fi
    if [ "$operations" -eq 0 ]; then
        if [ -z "$report" ]; then usage >&2; return 2; fi
        set -- -i -s
    fi

    need mktemp rm cat || return 1
    work=$(mktemp -d "${TMPDIR:-/tmp}/netadmin.XXXXXXXX") || return 1
    trap 'rm -rf -- "$work"' 0
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM

    if [ -n "$report" ]; then
        report_inputs_are_distinct "$@" || return 1
        prepare_report || return 1
    fi
    result=0
    run_checks "$@" || result=1
    if [ -n "$report" ]; then
        line '\nCódigo de saída das verificações: %s\n' "$result"
        save_report || result=1
    fi
    return "$result"
}

main "$@"
