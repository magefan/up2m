<?php
/**
 * Prepare store views of a freshly installed Magento 2 instance:
 *   - rename the default store view to "English"
 *   - add the "Ukrainian" store view
 *   - with "hyva": add "German" and "French" store views that use the Hyva theme
 *
 * Usage: php setup-stores.php <magento_root> [hyva]
 */

use Magento\Framework\App\Area;
use Magento\Framework\App\Bootstrap;
use Magento\Framework\App\Config\Storage\WriterInterface;
use Magento\Framework\App\State;
use Magento\Store\Model\ScopeInterface;
use Magento\Store\Model\StoreFactory;
use Magento\Theme\Model\ResourceModel\Theme\CollectionFactory as ThemeCollectionFactory;

if ($argc < 2 || !is_file($argv[1] . '/app/bootstrap.php')) {
    fwrite(STDERR, "Usage: php {$argv[0]} <magento_root> [hyva]\n");
    exit(1);
}

$withHyva = ($argv[2] ?? '') === 'hyva';

require $argv[1] . '/app/bootstrap.php';

try {
    $objectManager = Bootstrap::create(BP, $_SERVER)->getObjectManager();
    $objectManager->get(State::class)->setAreaCode(Area::AREA_ADMINHTML);

    $storeFactory = $objectManager->get(StoreFactory::class);

    $defaultStore = $storeFactory->create()->load('default', 'code');
    if (!$defaultStore->getId()) {
        throw new RuntimeException('Store view with code "default" not found');
    }
    $defaultStore->setName('English')->save();
    echo "Store view \"default\" renamed to English\n";

    $addStore = function (string $code, string $name, int $sortOrder) use ($storeFactory, $defaultStore): int {
        $store = $storeFactory->create()->load($code, 'code');
        if (!$store->getId()) {
            $store = $storeFactory->create();
            $store->setCode($code)
                ->setWebsiteId($defaultStore->getWebsiteId())
                ->setGroupId($defaultStore->getGroupId());
        }
        $store->setName($name)->setSortOrder($sortOrder)->setIsActive(1)->save();
        echo "Store view \"{$code}\" ({$name}) saved\n";

        return (int)$store->getId();
    };

    $addStore('uk', 'Ukrainian', 10);

    if ($withHyva) {
        $getThemeId = function (string $fullPath) use ($objectManager): int {
            $themeId = (int)$objectManager->get(ThemeCollectionFactory::class)->create()
                ->getThemeByFullPath($fullPath)
                ->getId();
            if (!$themeId) {
                throw new RuntimeException("Theme {$fullPath} is not registered");
            }

            return $themeId;
        };
        $lumaThemeId = $getThemeId('frontend/Magento/luma');
        $hyvaThemeId = $getThemeId('frontend/Hyva/default');
        $config = $objectManager->get(WriterInterface::class);

        // Hyva on a store view requires some theme to be set on the website level
        $config->save(
            'design/theme/theme_id',
            $lumaThemeId,
            ScopeInterface::SCOPE_WEBSITES,
            (int)$defaultStore->getWebsiteId()
        );

        foreach ([$addStore('de', 'German', 20), $addStore('fr', 'French', 30)] as $storeId) {
            $config->save('design/theme/theme_id', $hyvaThemeId, ScopeInterface::SCOPE_STORES, $storeId);
            // Hyva does not support the legacy Magento captcha
            $config->save('customer/captcha/enable', 0, ScopeInterface::SCOPE_STORES, $storeId);
            // Luma sample data adds styles.css to every page, it breaks Hyva layouts
            $config->save('design/head/includes', '', ScopeInterface::SCOPE_STORES, $storeId);
        }
        echo "Hyva theme enabled for German and French store views\n";
    }
} catch (\Throwable $e) {
    fwrite(STDERR, "ERROR: {$e->getMessage()}\n{$e->getTraceAsString()}\n");
    exit(1);
}
