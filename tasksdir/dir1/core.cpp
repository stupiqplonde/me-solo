#include <iostream>
#include <vector>
#include <algorithm>

int main() {
    std::ios::sync_with_stdio(false);
    std::cin.tie(nullptr);

    size_t n;
    if (!(std::cin >> n)) return 0;

    std::vector<long long> numbers(n);
    for (size_t i = 0; i < n; ++i) {
        std::cin >> numbers[i];
    }

    std::sort(numbers.begin(), numbers.end());

    for (size_t i = 0; i < n; ++i) {
        std::cout << numbers[i] << (i + 1 == n ? '\n' : ' ');
    }

    return 0;
}