Wersja 3.12.1 – poprawka po raporcie z 3.12.0.

- Źródło, które wysyła obraz wolniej, niż on trwa (porcje co 2–4 s): aplikacja trzy razy z rzędu uruchamiała to samo źródło od nowa, bo po każdym uruchomieniu licznik zacięć zaczynał od zera. Teraz historia zacięć zostaje przy źródle, a gdy obraz stoi 15 s i jest zapasowe źródło, aplikacja od razu na nie przechodzi. Przejście następuje też po dwóch długich zacięciach (razem co najmniej 12 s), bez czekania na trzecie.
