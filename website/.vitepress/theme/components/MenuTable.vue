<script setup lang="ts">
// §8.18's action menus for the manual, from data/product.json (scripts/extract.mjs reads Actions.swift).
import product from '../../../data/product.json'
const kinds = [
  { key: 'file', label: 'A file' },
  { key: 'directory', label: 'A folder' },
  { key: 'app', label: 'An application' },
] as const
</script>

<template>
  <div class="table-wrap">
    <table>
      <thead><tr><th>Selected</th><th>Actions, in order</th></tr></thead>
      <tbody>
        <tr v-for="k in kinds" :key="k.key">
          <td>{{ k.label }}</td>
          <td>{{ product.menus[k.key].join(' · ') }}<template v-if="k.key !== 'app'"> · {{ product.menus.trash }}</template></td>
        </tr>
      </tbody>
    </table>
  </div>
</template>
