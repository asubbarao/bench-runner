#!/bin/bash
# Stands in for an afternoon of real use of shop.sql on port $1: mostly a few busy customers, some orders, a report now and then, and requests that a benchmark must leave out.
url=http://127.0.0.1:$1
curl -s -o /dev/null --retry 60 --retry-connrefused --retry-delay 1 "$url/" || { echo "nothing answers on port $1" >&2; exit 1; }
for i in $(seq 400); do
    case $((i % 10)) in
        0) echo "url = \"$url/regions?min_amount=$((i % 3 * 100))\"" ;;
        1 | 2 | 3) echo "url = \"$url/orders/$((i * 1237 % 500000 + 1))\"" ;;
        *) echo "url = \"$url/customers/$((i * i % 97 * 200 + 7))/orders\"" ;;
    esac
    echo 'output = "/dev/null"'
done | curl -s --config - > /dev/null
curl -s -o /dev/null "$url/orders/999999999"                                       # answered with 404
curl -s -o /dev/null "$url/regions?min_amount=1&x=%27\$(reboot)'"                  # somebody is trying something
curl -s -o /dev/null -H 'Content-Type: application/json' -d '{"customer_id":7,"region":"north","amount":12.5}' "$url/orders"
