import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;

public class FakeShop {

    record Item(String name, int cents, int quantity) {}

    static int total(List<Item> items) {
        return items.stream().mapToInt(item -> item.cents() * item.quantity()).sum();
    }

    static int applyDiscount(int cents, int percent) {
        return cents - (cents * percent / 100);
    }

    static void check(boolean condition, String message) {
        if (!condition) {
            throw new IllegalStateException(message);
        }
    }

    public static void main(String[] args) throws Exception {
        String version = Files.readString(Path.of("VERSION")).trim();
        List<Item> cart = List.of(new Item("keyboard", 4999, 1), new Item("mouse", 1999, 2));
        int total = total(cart);
        check(total == 8997, "cart total must be 8997 but was " + total);
        check(applyDiscount(total, 10) == 8098, "10 percent discount must floor to 8098");
        check(applyDiscount(total, 0) == total, "no discount must keep the total");
        System.out.println("fake-shop " + version + " selftest ok, cart total " + total);
    }
}
