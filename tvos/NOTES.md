Wersja 3.6.4.

- Naprawiona przyczyna rosnącej pamięci przy Live TV: bufor wejściowy strumienia zachowywał całą odebraną transmisję (przy długim oglądaniu jednego kanału ok. 45 MB na minutę, do 1,8 GB). Skutkiem były ostrzeżenia systemu o pamięci, przycięcia obrazu i zamykanie aplikacji. Teraz bufor zawsze trzyma tylko niepełną końcówkę pakietu (< 188 bajtów).
- Usunięty „zawór pamięci” z 3.6.3 – nie otwiera już odtwarzacza na nowo (żadnych mignięć). Zostaje tylko zapis w dzienniku, gdyby pamięć jednak rosła.
