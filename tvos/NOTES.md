Wersja 3.5.0 – niezawodność i wydajność.

- Diagnostyka wyjść z aplikacji: ślad stanu co 5 s, pamięć w dzienniku co minutę, zapis rodzaju błędu programu. Po ponownym uruchomieniu raport mówi, czy poprzednie zakończyło się nieoczekiwanie i w jakim stanie.
- Mniej pamięci podczas Live TV: filmy i seriale wczytują się dopiero przy wejściu w Filmy, Seriale, Ulubione lub Szukaj (albo po 20 s na ekranie Start, gdy nic nie gra). Mniejszy bufor dla odtwarzacza Apple (do 50 s / 64 MB). Okładki zmniejszane od razu przy dekodowaniu. Przy ostrzeżeniu systemu o pamięci aplikacja zwalnia okładki i podglądy.
- Przełączanie ▲▼: kanał otwiera się, gdy pilot zatrzyma się na 0,35 s (nazwa i logo od razu na pasku). Mniej zamykania i otwierania odtwarzacza przy szybkim przełączaniu.
- Strażnik: gdy obraz stoi 15 s, a dane od dostawcy płyną, kanał uruchamia się od nowa.
- Szybszy start: lista kanałów z pamięci urządzenia, świeża lista podmienia ją w tle.
- Wybór lepszego źródła: kanał, który ostatnio często się zacinał, zaczyna od źródła zapasowego, które działało dobrze. Jakość liczona osobno dla każdego źródła.
- Strona w przeglądarce: stan na żywo (pamięć, kanał, zapas, zacięcia) i przyciski pobrania raportu i próbki.
- Raport i strona ustawień nie odczytują stanu odtwarzacza z innego wątku.
- Test odporności parsera strumienia przy każdym budowaniu (tysiące uszkodzonych strumieni).
