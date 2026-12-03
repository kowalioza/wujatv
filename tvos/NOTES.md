Wersja 3.15.1 – źródła nadające porcjami.

- Kanał wysyłany przez dostawcę porcjami co ok. 10 s (np. Polsat Sport Extra 4): aplikacja uznawała 7 s ciszy za awarię i co 20 s łączyła się od nowa, a serwer za każdym razem powtarzał 9 s starego obrazu. Próg ponownego łączenia rośnie teraz razem z przerwami danego kanału (do 14 s).
- VLC na takim kanale grał z zapasem ok. 1 s i zacinał się przy każdej porcji. Teraz przed startem zbiera zapas pokrywający przerwę (gdy kanał jest już znany), a gdy zapas okaże się za mały w trakcie – jednorazowo otwiera się ponownie z właściwym.
- Przerwy w dostawie są zapamiętywane dla kanału także wtedy, gdy nie skończyły się wykrytym zacięciem.
- Miernik napływu ocenia źródło z 30 s, więc nadawanie porcjami nie jest już oznaczane jako „źródło nie nadąża”.
