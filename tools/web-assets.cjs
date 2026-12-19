// Prepend the exact set of published assets to the standalone browser loader.
const {createHash} = require('node:crypto');
const {readFileSync} = require('node:fs');
const {basename} = require('node:path');
const [loader, ...files] = process.argv.slice(2);
const assets = {};
for (const file of files) {
    assets[basename(file)] = createHash('sha256').update(readFileSync(file)).digest('hex');
}
console.log('var miserAssets = ' + JSON.stringify(assets) + ';');
process.stdout.write(readFileSync(loader));
