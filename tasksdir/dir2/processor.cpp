#include <iostream>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>
#include <algorithm>
#include <numeric>
#include <iomanip>

int main() {
    std::ifstream in("tasks.txt");
    if (!in.is_open()) {
        std::cerr << "Error: cannot open tasks.txt\n";
        return 1;
    }

    // Открываем файл ответов в режиме дозаписи (append)
    std::ofstream out("answers.txt", std::ios::app);
    if (!out.is_open()) {
        std::cerr << "Error: cannot open answers.txt\n";
        return 1;
    }

    std::string line;
    int line_no = 0;

    while (std::getline(in, line)) {
        if (line.find_first_not_of(" \t\r\n") == std::string::npos) continue;
        line_no++;

        std::istringstream iss(line);
        std::string cmd;
        iss >> cmd;

        std::string result = "ERROR: unknown command";

        if (cmd == "SUM" || cmd == "MAX" || cmd == "MIN" || cmd == "SORT" || cmd == "AVG") {
            std::vector<long long> nums;
            long long x;
            while (iss >> x) nums.push_back(x);

            if (nums.empty()) {
                result = "ERROR: no numbers";
            } else if (cmd == "SUM") {
                long long s = std::accumulate(nums.begin(), nums.end(), 0LL);
                result = std::to_string(s);
            } else if (cmd == "MAX") {
                result = std::to_string(*std::max_element(nums.begin(), nums.end()));
            } else if (cmd == "MIN") {
                result = std::to_string(*std::min_element(nums.begin(), nums.end()));
            } else if (cmd == "SORT") {
                std::sort(nums.begin(), nums.end());
                std::ostringstream oss;
                for (size_t i = 0; i < nums.size(); ++i) {
                    if (i) oss << " ";
                    oss << nums[i];
                }
                result = oss.str();
            } else if (cmd == "AVG") {
                double sum = std::accumulate(nums.begin(), nums.end(), 0.0);
                double avg = sum / nums.size();
                std::ostringstream oss;
                oss << std::fixed << std::setprecision(2) << avg;
                result = oss.str();
            }
        } else if (cmd == "REV") {
            std::string arg;
            std::getline(iss, arg);
            if (!arg.empty() && arg[0] == ' ') arg.erase(0, 1);
            if (!arg.empty() && arg.back() == '\r') arg.pop_back();
            std::reverse(arg.begin(), arg.end());
            result = arg;
        } else if (cmd == "MUL") {
            long long a, b;
            if (iss >> a >> b) {
                result = std::to_string(a * b);
            } else {
                result = "ERROR: need 2 numbers";
            }
        }

        out << line_no << "|" << result << "\n";
    }

    std::cout << "Processed tasks: " << line_no << ". Answers appended to answers.txt\n";
    return 0;
}