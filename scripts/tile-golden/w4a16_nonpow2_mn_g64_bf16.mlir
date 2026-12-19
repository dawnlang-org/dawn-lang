cuda_tile.module @m {
  entry @w4a16_nonpow2_mn_g64_bf16(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<i32>>, %arg2: tile<ptr<bf16>>, %arg3: tile<ptr<bf16>>, %arg4: tile<ptr<bf16>>) {
    %0 = make_token : token
    %1 = iota : tile<8xi32>
    %2 = constant <i32: 4> : tile<8xi32>
    %3 = muli %1, %2 : tile<8xi32>
    %4 = reshape %3 : tile<8xi32> -> tile<1x1x8xi32>
    %5 = constant <f32: 0.0> : tile<16x64xf32>
    %6 = constant <i32: 0> : tile<i32>
    %7 = constant <i32: 6> : tile<i32>
    %8 = constant <i32: 1> : tile<i32>
    %9 = for %10 in (%6 to %7, step %8) : tile<i32> iter_values(%11 = %5) -> (tile<16x64xf32>) {
      %12 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
      %13 = make_tensor_view %12, shape = [19, 192], strides = [192, 1] : tensor_view<19x192xbf16, strides=[192, 1]>
      %14 = make_partition_view %13 : partition_view<tile=(16x32), padding_value = zero, tensor_view<19x192xbf16, strides=[192, 1]>, dim_map=[0, 1]>
      %15, %16, %17 = get_tile_block_id : tile<i32>
      %18, %19 = load_view_tko weak %14[%15, %10] token=%0 : partition_view<tile=(16x32), padding_value = zero, tensor_view<19x192xbf16, strides=[192, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<16x32xbf16>, token
      %20 = assume div_by<16>, %arg1 : tile<ptr<i32>>
      %21 = make_tensor_view %20, shape = [192, 17], strides = [17, 1] : tensor_view<192x17xi32, strides=[17, 1]>
      %22 = make_partition_view %21 : partition_view<tile=(32x8), padding_value = zero, tensor_view<192x17xi32, strides=[17, 1]>, dim_map=[0, 1]>
      %23, %24, %25 = get_tile_block_id : tile<i32>
      %26, %27 = load_view_tko weak %22[%10, %24] token=%0 : partition_view<tile=(32x8), padding_value = zero, tensor_view<192x17xi32, strides=[17, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<32x8xi32>, token
      %28 = reshape %26 : tile<32x8xi32> -> tile<32x8x1xi32>
      %29 = broadcast %28 : tile<32x8x1xi32> -> tile<32x8x8xi32>
      %30 = constant <i32: 31> : tile<1x1x8xi32>
      %31 = andi %4, %30 : tile<1x1x8xi32>
      %32 = broadcast %31 : tile<1x1x8xi32> -> tile<32x8x8xi32>
      %33 = shri %29, %32 unsigned : tile<32x8x8xi32>
      %34 = constant <i32: 15> : tile<32x8x8xi32>
      %35 = andi %33, %34 : tile<32x8x8xi32>
      %36 = reshape %35 : tile<32x8x8xi32> -> tile<32x64xi32>
      %37 = itof %36 signed rounding<nearest_even> : tile<32x64xi32> -> tile<32x64xf32>
      %38 = constant <i32: 2> : tile<i32>
      %39 = divi %10, %38 signed : tile<i32>
      %40 = assume div_by<16>, %arg2 : tile<ptr<bf16>>
      %41 = make_tensor_view %40, shape = [3, 136], strides = [136, 1] : tensor_view<3x136xbf16, strides=[136, 1]>
      %42 = make_partition_view %41 : partition_view<tile=(1x64), padding_value = zero, tensor_view<3x136xbf16, strides=[136, 1]>, dim_map=[0, 1]>
      %43, %44 = load_view_tko weak %42[%39, %24] token=%0 : partition_view<tile=(1x64), padding_value = zero, tensor_view<3x136xbf16, strides=[136, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x64xbf16>, token
      %45 = ftof %43 rounding<nearest_even> : tile<1x64xbf16> -> tile<1x64xf32>
      %46 = broadcast %45 : tile<1x64xf32> -> tile<32x64xf32>
      %47 = assume div_by<16>, %arg3 : tile<ptr<bf16>>
      %48 = make_tensor_view %47, shape = [3, 136], strides = [136, 1] : tensor_view<3x136xbf16, strides=[136, 1]>
      %49 = make_partition_view %48 : partition_view<tile=(1x64), padding_value = zero, tensor_view<3x136xbf16, strides=[136, 1]>, dim_map=[0, 1]>
      %50, %51 = load_view_tko weak %49[%39, %24] token=%0 : partition_view<tile=(1x64), padding_value = zero, tensor_view<3x136xbf16, strides=[136, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x64xbf16>, token
      %52 = ftof %50 rounding<nearest_even> : tile<1x64xbf16> -> tile<1x64xf32>
      %53 = broadcast %52 : tile<1x64xf32> -> tile<32x64xf32>
      %54 = subf %37, %53 rounding<nearest_even> : tile<32x64xf32>
      %55 = mulf %54, %46 rounding<nearest_even> : tile<32x64xf32>
      %56 = ftof %55 rounding<nearest_even> : tile<32x64xf32> -> tile<32x64xbf16>
      %57 = mmaf %18, %56, %11 : tile<16x32xbf16>, tile<32x64xbf16>, tile<16x64xf32>
      continue %57 : tile<16x64xf32>
    }
    %58 = ftof %9 rounding<nearest_even> : tile<16x64xf32> -> tile<16x64xbf16>
    %59 = assume div_by<16>, %arg4 : tile<ptr<bf16>>
    %60 = make_tensor_view %59, shape = [19, 136], strides = [136, 1] : tensor_view<19x136xbf16, strides=[136, 1]>
    %61 = make_partition_view %60 : partition_view<tile=(16x64), padding_value = zero, tensor_view<19x136xbf16, strides=[136, 1]>, dim_map=[0, 1]>
    %62, %63, %64 = get_tile_block_id : tile<i32>
    %65, %66, %67 = get_tile_block_id : tile<i32>
    %68 = store_view_tko weak %58, %61[%62, %66] token=%0 : tile<16x64xbf16>, partition_view<tile=(16x64), padding_value = zero, tensor_view<19x136xbf16, strides=[136, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    return
  }
}
