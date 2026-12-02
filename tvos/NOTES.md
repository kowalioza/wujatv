Wersja 3.11.2 – poprawki po raporcie z 3.11.1.

- Kanały, które dostawca uruchamia dopiero na żądanie (pierwsze dane po 3–5 s): aplikacja ponawiała połączenie po 4,5 s, czyli tuż przed pierwszymi danymi, i start zaczynał się od nowa, a często kończył przejściem na inne konto. Teraz cierpliwość zależy od typowego czasu odpowiedzi konta (do 7 s), a gdy serwer już przyjął połączenie, aplikacja czeka na dane zamiast zmieniać źródło.
- Czas przeznaczony na ponowioną próbę nie jest już skracany przez późniejszy, krótszy wpis.
