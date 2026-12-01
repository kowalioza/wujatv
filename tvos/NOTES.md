Wersja 3.6.2.

- Live TV: koniec komunikatu „konto jest używane na innym urządzeniu” i zrywania transmisji, które powodowała sama aplikacja. Przy zmianie kanału, ponownym łączeniu albo po podglądzie klatki nowe połączenie ze strumieniem czekało krócej, niż dostawca potrzebował na zwolnienie poprzedniego – przez chwilę widział dwa połączenia na koncie z limitem 1. Teraz aplikacja na takim koncie sprawdza u dostawcy liczbę aktywnych połączeń i łączy się dopiero, gdy poprzednie jest zwolnione (zwykle ułamek sekundy, najwyżej 4 s).
- Komunikat o innym urządzeniu pokazuje się tylko wtedy, gdy po zamknięciu połączenia aplikacji konto nadal jest zajęte (trzy sprawdzenia w ciągu ok. 4,5 s).
- Podglądy klatek: jedno połączenie naraz z odstępem 0,8 s, zawczasu tylko sąsiedni kanał wyżej i niżej.
