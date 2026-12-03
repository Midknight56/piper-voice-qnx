"""Check the draft word rule without making network requests."""

from unittest import TestCase, main

import check


class WordTest(TestCase):
    def test_product_words_pass_and_vendor_and_process_words_fail(self):
        for text in ("The AI checker reads the words.", "The voice model runs on the guest.", "The agent waits."):
            with self.subTest(text=text):
                self.assertIsNone(check.BANNED.search(text))
        for word in ("Co" + "dex", "Clau" + "de", "Gem" + "ini", "worker", "lane", "lead"):
            with self.subTest(word=word):
                self.assertIsNotNone(check.BANNED.search(f"Made with {word}."))


if __name__ == "__main__":
    main()
